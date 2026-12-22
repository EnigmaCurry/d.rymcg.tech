# Commentario

[Commentario](https://gitlab.com/comentario/comentario) is a comment
platform for your websites.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

## Config

```
make config
```

## Install

```
make install
```

## Create superuser

Open the web interface:

```
make open
```

Your web browser should automatically open the interface.

*IMPORTANT:* _Immediately_ register a new user account. The first user
that registers automatically becomes the superuser.


## Adding comments to a web page

In the commentario admin console, add the domain name of the page you
wish to add comments to. Only domains that have been configured are
allowed to render comments.

Add the following HTML block to any webpage. Modify the domain name in
the script src tag to match your commentario deployment URL
(`COMMENTARIO_TRAEFIK_HOST`). The CSS style is optional, but it will
ensure that it renders correctly with a dark background:

```
<script defer src="https://commentario.example.com/comentario.js"></script>
<comentario-comments></comentario-comments>

<style>
  comentario-comments .comentario-root {
  background-color: #1a1a1a !important; /* Dark background */
  color: #f0f0f0 !important;           /* Light text */
}

comentario-comments .comentario-root * {
  color: inherit !important;
  background-color: transparent !important;
  border-color: #444 !important;
}

/* Optional: override specific muted or themed classes */
.comentario-text-muted {
  color: #aaa !important;
}

.comentario-bg-anonymous,
.comentario-bg-6,
.comentario-bg-29 {
  background-color: #333 !important;
}

/* Optional: style buttons and toolbars for visibility */
.comentario-btn {
  background-color: #333 !important;
  color: #fff !important;
  border: 1px solid #555 !important;
}

.comentario-btn:hover {
  background-color: #444 !important;
}
</style>

```

## Backups

`backup-volume` runs a `backup-volume.archive-pre` command in the `postgres`
container that writes `commentario.dump` and `globals.sql` to the
`commentario_database_dump` volume. Include `commentario_database_dump` in
`BACKUP_VOLUMES` and do **not** include the raw `commentario_database` volume.
Restore with `psql -f globals.sql` followed by
`pg_restore -Fc -d <db> commentario.dump`. Restore into a new, empty
database: `pg_restore` into an existing one reports duplicate-object errors
(add `--clean --if-exists` to overwrite).
