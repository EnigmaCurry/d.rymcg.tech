# drtctl providers

`drtctl` loads `providers/<name>.sh` from the inventory `PROVIDER`
(default `digitalocean`). The core CLI owns SSH, the sworkstation
bootstrap, app install, health probes, and S3/SOPS export. A provider
owns the machine, its firewall, and any DNS or object-storage account
it can manage.

Implement these functions. They use the helpers in `lib/common.sh`
(`rw`, `ro`, `is_dry`, `fault`, `save_inventory`, `HOST`, `ROOT_DOMAIN`).
Set `PROVIDER_CONFIG_KEYS` and `PROVIDER_STATE_KEYS` to the inventory
fields this driver writes. Prefix them with the provider (`DO_`, …).

| Function | Required | What it does |
|---|---|---|
| `provider_init_args` | yes | Parse one provider-specific `init` option. Set `PROVIDER_ARG_SHIFT` to how many arguments were consumed and return 0, or return 1 if the option is not yours. |
| `provider_init_validate` | yes | Fill defaults and reject bad values. Set `ROOT_DOMAIN` when this provider knows the zone. |
| `provider_up_infra` | yes | Create the machine, keys, firewall, and DNS. Write `HOST` and the provider ids. Idempotent. |
| `provider_status` | yes | Print machine, backup, firewall, and DNS state. Read-only. |
| `provider_backup_now` | yes | Take an on-demand snapshot or backup. |
| `provider_has_backups` | yes | Return 0 and print what would be lost if backups exist, or return 1 if destroy would not delete backups. Core `destroy` then requires `--delete-backups`. |
| `provider_destroy` | yes | Remove the machine and provider resources. Honor `DELETE_USER_KEY` and `KEEP_DNS`. Core has already checked `--confirm-name`, `--yes`, and `--delete-backups`. |
| `provider_dns_record TYPE NAME DATA` | no | Create or update one DNS record. Omit it when the provider does not own DNS; core prints the record for the operator. |
| `provider_acme_hostmaster` | no | Print the hostmaster mailbox domain. Default is `ROOT_DOMAIN`. |
| `provider_rekey_account` | no | Replace the bot key stored at the provider after a local `rekey --update-do` (or a future provider flag). |
| `provider_plan` | no | Print what `up-infra` would create. |
| `provider_storage_create` | no | Create an object-storage bucket and keys. |
| `provider_storage_destroy` | no | Empty and delete that bucket and the provider keys. Core `storage-destroy` requires `--yes` and `--delete-backups`. |

`export-env` does not call the provider. It uploads to any S3-compatible
endpoint in `S3_ENDPOINT` / `S3_BUCKET` / `S3_REGION` / `S3_PREFIX`, with
credentials from `S3_CREDS_FILE` or the environment.

DigitalOcean is `providers/digitalocean.sh`. A Proxmox driver or a
generic SSH bring-your-own-host driver would be new files here; they are
not implemented yet.
