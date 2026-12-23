"""Stage a Hugging Face model revision into the models container, for vLLM's
Run:ai Model Streamer (--load-format runai_streamer, model az://...).

The Azure twin of eks scripts/stage-model.py: the revision is resolved to its
Hub commit sha, the files go to az://models/<model, lower case, "/" -> "--">/<sha>/
so a URI names exactly one set of weights, and every downloaded file is
checked against the Hub's own digest of that revision (SHA-256 for LFS files,
the git blob id for the others) before anything is uploaded. The upload is
`az storage blob upload-batch --auth-mode login` (Entra ID: the account has
shared keys off), without --overwrite: one revision is staged once. The
SHA-256 list goes next to the prefix, as <prefix>.sha256sums, so the session
can compare what the pods read with what was checked here. Not signed: the
operator's signature check reads s3:// only (README, gaps).

Usage: stage-model.py MODEL REVISION ACCOUNT OUT_DIR
"""
import argparse, hashlib, json, os, subprocess, sys
from huggingface_hub import HfApi, snapshot_download

PATTERNS = ["*.json", "*.safetensors", "*.txt", "*.model"]
CONTAINER = "models"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def git_blob_id(path):
    with open(path, "rb") as f:
        data = f.read()
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def az(*args):
    subprocess.run(["az", *args, "--auth-mode", "login", "--only-show-errors", "--output", "none"], check=True)


def main():
    a = argparse.ArgumentParser()
    a.add_argument("model"); a.add_argument("revision"); a.add_argument("account"); a.add_argument("out")
    args = a.parse_args()

    info = HfApi().model_info(args.model, revision=args.revision, files_metadata=True)
    sha = info.sha
    hub = {s.rfilename: s for s in info.siblings}
    d = snapshot_download(args.model, revision=sha, allow_patterns=PATTERNS)

    files = []
    for f in sorted(os.listdir(d)):
        p = os.path.join(d, f)
        s = hub.get(f)
        if s is None:
            sys.exit(f"{f}: not in the Hub's file list of {sha}")
        digest = sha256(p)
        if s.lfs:
            if digest != s.lfs.sha256:
                sys.exit(f"{f}: SHA-256 {digest} differs from the Hub's {s.lfs.sha256}")
        elif git_blob_id(p) != s.blob_id:
            sys.exit(f"{f}: git blob id differs from the Hub's {s.blob_id}")
        files.append((f, os.path.getsize(p), digest))
    print(f"{len(files)} files match the Hub's digests of {args.model}@{sha}")

    prefix = f"{args.model.lower().replace('/', '--')}/{sha}"
    os.makedirs(args.out, exist_ok=True)
    sums = os.path.join(args.out, "sha256sums")
    with open(sums, "w") as fh:
        for f, _, h in files:
            fh.write(f"{h}  {f}\n")
    # snapshot_download's directory holds symlinks into the cache: upload-batch
    # follows them and uploads the files.
    az("storage", "blob", "upload-batch", "--account-name", args.account, "--destination", CONTAINER,
       "--destination-path", prefix, "--source", d, "--pattern", "*", "--no-progress")
    az("storage", "blob", "upload", "--account-name", args.account, "--container-name", CONTAINER,
       "--name", f"{prefix}.sha256sums", "--file", sums, "--no-progress")
    uri = f"az://{CONTAINER}/{prefix}"
    json.dump({"model": args.model, "revision": sha, "uri": uri, "files": [[f, s] for f, s, _ in files],
               "sha256": {f: h for f, _, h in files}}, open(os.path.join(args.out, "staged.json"), "w"), indent=1)
    print(f"staged {args.model}@{sha} to {uri} in account {args.account}: {len(files)} files, "
          f"{sum(s for _, s, _ in files)/1e9:.2f} GB")


if __name__ == "__main__":
    main()
