# Terraform output goes to public workflow logs. GitHub masks the values of
# the repository's secrets, but not other account ids, nor the same ids
# inside base64 (the azurerm_client_config data source prints one). Used as:
# terraform ... | sed -uE -f ci/redact.sed   (bash -o pipefail)
s/\[id=[^]]*\]/[id=redacted]/g
s/[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}/<uuid>/g
