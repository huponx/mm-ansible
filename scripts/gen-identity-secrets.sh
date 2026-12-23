#!/usr/bin/env bash
# Generates new values for the identity and gatekeeper secrets and prints them as the YAML block to paste
# into the vault file (make vault-edit F=k8s_secrets_vault.yml). Nothing is written to disk.
#
#   scripts/gen-identity-secrets.sh | pbcopy        # macOS: keep the values out of the terminal and its history
#
# Secrets: identity-signing-key (EC P-256 PEM), identity-mfa-key, gatekeeper-session, identity-admin (temporary
# password of the first admin, read by the identity setup Job; it must be changed at the first sign in) and
# gatekeeper-client (client secret of gatekeeper, set on the client by the same Job) and dictionary-client
# (client secret of dictionary, which calls identity on behalf of the user) and courier-client (client secret of
# courier, which resolves users and registers its permissions with identity) and workspace-client, finance-client, billing-client, calendar-client and integration-client
# (client secrets of the workspace, finance, billing and calendar services: they register their permissions with identity, finance also
# exchanges tokens for the workspace service), plus integration-credential-key (encrypts the provider credentials of the integration service), audit-client (client secret of the audit service: it registers its permissions with identity and reads workspaces) and audit-pseudonym-key (HMAC key of the pseudonyms of the audit trail; to rotate it keep the old one in AUDIT_PSEUDONYM_KEY_PREVIOUS, audit/README.md "Rotating the pseudonym key"). The VAPID key of Web Push is made apart:
# `go run ./cmd/courierctl vapid` in courier (README of courier, "Browser notifications").
# Run it again only to ROTATE: new MFA keys must be PREPENDED to the old ones (README, "Identity and gatekeeper secrets").
set -euo pipefail
command -v openssl >/dev/null || { echo "openssl is required" >&2; exit 1; }

key=$(openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null)
mfa="k1:$(openssl rand -base64 32)"
session="k1:$(openssl rand -base64 32)"
admin=$(openssl rand -base64 24 | tr '+/' '-_' | tr -d '=\n')
client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
dict_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
courier_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
workspace_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
finance_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
integration_credential="k1:$(openssl rand -base64 32)"
integration_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
billing_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
calendar_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
utilities_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
agenda_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
timeline_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
chess_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
media_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
media_signing=$(openssl rand -hex 32)
library_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
library_signing=$(openssl rand -hex 32)
transcoder_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
transcoder_signing=$(openssl rand -hex 32)
audit_client=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')
audit_pseudonym=$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n')

echo "# Add under vault_k8s_secrets: in k8s_secrets_vault.yml (kid k1, set IDENTITY_SIGNING_KEY_ID in mm-deploy to match)"
echo "  application-identity-signing-key:"
echo "    signing.pem: |"
printf '%s\n' "$key" | sed 's/^/      /'
echo "  application-identity-mfa-key:"
echo "    keys: \"$mfa\""
echo "  application-gatekeeper-session:"
echo "    keys: \"$session\""
echo "  application-identity-admin:"
echo "    password: \"$admin\"    # temporary: the first admin must change it; remove it from the vault after the first sign in"
echo "  application-gatekeeper-client:"
echo "    secret: \"$client\""
echo "  application-dictionary-client:"
echo "    secret: \"$dict_client\""
echo "  application-courier-client:"
echo "    secret: \"$courier_client\""
echo "  application-workspace-client:"
echo "    secret: \"$workspace_client\""
echo "  application-finance-client:"
echo "    secret: \"$finance_client\""
echo "  application-billing-client:"
echo "    secret: \"$billing_client\""
echo "  application-integration-client:"
echo "    secret: \"$integration_client\""
echo "  application-integration-credential-key:"
echo "    keys: \"$integration_credential\"    # losing it makes every stored provider credential unreadable; to rotate PREPEND a new key"
echo "  application-calendar-client:"
echo "    secret: \"$calendar_client\""
echo "  application-utilities-client:"
echo "    secret: \"$utilities_client\""
echo "  application-agenda-client:"
echo "    secret: \"$agenda_client\""
echo "  application-agenda-storage:    # NOT generated: the API token of the R2 bucket of agenda (Cloudflare: R2 > Manage API tokens, Object Read & Write on that bucket)"
echo "    access-key-id: \"<R2 access key id>\""
echo "    secret-access-key: \"<R2 secret access key>\""
echo "  application-timeline-client:"
echo "    secret: \"$timeline_client\""
echo "  application-timeline-storage:    # NOT generated: the API token of the R2 bucket of timeline (Cloudflare: R2 > Manage API tokens, Object Read & Write on that bucket)"
echo "    access-key-id: \"<R2 access key id>\""
echo "    secret-access-key: \"<R2 secret access key>\""
echo "  application-chess-client:"
echo "    secret: \"$chess_client\""
echo "  application-media-client:"
echo "    secret: \"$media_client\""
echo "  application-media-signing-key:"
echo "    key: \"$media_signing\"    # HMAC key of the signed URLs of media; changing it invalidates every URL given out"
echo "  application-library-client:"
echo "    secret: \"$library_client\""
echo "  application-library-signing-key:"
echo "    key: \"$library_signing\"    # HMAC key of the signed URLs of the library file plane; changing it invalidates every URL given out"
echo "  application-transcoder-client:"
echo "    secret: \"$transcoder_client\""
echo "  application-transcoder-signing-key:"
echo "    key: \"$transcoder_signing\"    # HMAC key of the upload and preview links of transcoder"
echo "  application-audit-client:"
echo "    secret: \"$audit_client\""
echo "  application-audit-pseudonym-key:"
echo "    key: \"$audit_pseudonym\"    # to rotate, keep the old value in AUDIT_PSEUDONYM_KEY_PREVIOUS (audit/README.md)"
