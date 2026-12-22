# d.rymcg.tech

[![License: MIT](_meta/img/license-MIT.svg)](https://github.com/EnigmaCurry/d.rymcg.tech/blob/master/LICENSE.txt)
[![Chat on Matrix](_meta/img/matrix-badge.svg)](https://matrix.to/#/#d.rymcg.tech:enigmacurry.com)

d.rymcg.tech is a collection of open-source Docker Compose projects
and command line tools to manage your remote Docker services from your
workstation or by an agent.

## Features

 * Docker can be deployed anywhere, e.g.:
 
   * A public server in the cloud (DigitalOcean droplet, AWS EC2, etc.).
     `d droplet quick` builds a DigitalOcean droplet with DNS, Traefik
     and a wildcard TLS certificate in one step
     ([DIGITALOCEAN.md](DIGITALOCEAN.md)).
   * A public server running at home via direct port forwarding from your
     internet router.
   * A private server (at home or in the cloud) that requires a VPN to connect
     (WireGuard).
   * A public server (at home and/or roaming), without direct port
     forwarding, but accessible with the help of a public (cloud)
     sentry VPN (WireGuard).
   * A [Tor hidden service](tor#readme) — expose any Traefik service
     as a `.onion` address with zero reconfiguration.

 * d.rymcg.tech has a clean separation for the roles of workstation
   and server:
   
   * All source files and CLI tools live on your workstation. All
     administration is performed on your workstation. You should never
     need to directly SSH into the server's shell. A workstation may
     control several servers.
   * The server's only job is to build and run the Docker containers
     that your workstation tells it how to.

 * All configuration is sourced from environment variables written in
   `.env` files on your workstation. Each service deployment has a
   separate `.env_{CONTEXT}_{INSTANCE}` file (per project directory,
   per docker context, per instance). Set `DRT_ENV_DIR` to keep the
   root `.env_{CONTEXT}` file, the per-project env files, and the
   generated compose overrides in that directory instead of in the
   clone. See [AGENTS.md](AGENTS.md).

 * Every sub-project has a `Makefile`, with common targets, to wrap
   all Docker commands and administrative functions for that project,
   e.g.:
   
   * `make config` is a wizard to help you configure the `.env` file.
   * `make install` installs the configured application on the server.
   * `make open` opens the installed application in your workstation's
     web browser.
   * `make uninstall` tears down, and removes, a project's containers,
     but keep the data volumes.
   * `make destroy` is like uninstall, but will delete the data
     volumes as well.
   * `make readme` opens the current project's README.md in your
     workstation's web browser.
   * Note: `make` requires that your current working directory is
     where the Makefile is, so you must `cd` into the proper
     sub-directory before running `make`.
   
 * This project provides a command line alternative to `make` named
   `d.rymcg.tech` (or `d` alias) that provides a global command
   structure and re-wraps all of the sub-project `make` commands, but
   unlike `make`, it works from any directory (e.g., `d make whoami
   config`, `d make whoami install` ...) 
   
 * The `d.rymcg.tech` command and `d` alias operate on your current
   Docker context. To switch between contexts you run `d context`
   (runs `docker context use XXX`). You may also setup additional Bash
   aliases to control various Docker contexts explicitly (e.g., `prod
   make whoami config`, `prod make whoami install`.) and which are not
   dependent on the current context.

 * This repository is non-proprietary and designed for anyone to use.
   It only offers services that have open source licenses. If you would
   like to add additional open-source services to this repository, consider
   opening a Pull Request to add to this collection. You may also create
   projects in external git repositories, license them however you wish,
   and still benefit from the same command line tooling.

 * [Traefik](traefik#traefik) is deployed as the front door proxy for
   all of your services (HTTP / TCP / UDP). Traefik provides TLS
   termination and sentry authentication/authorization middleware
   (mTLS, OAuth, HTTP Basic, IP source range). Applications define
   their own routes (domain names, paths, etc.), and other Traefik
   middleware config, via container labels.

 * All Docker images can be [archived and restored](ARCHIVE.md) for
   deployment on air-gapped machines without internet access. Images
   are saved as compressed archives with integrity hashes on your
   workstation, and can be transferred to any Docker host. Set
   `BUILD=false` to skip image builds and deploy entirely from the
   restored images.

 * d.rymcg.tech focuses on the needs of the full-stack self-hoster.
     You can deploy your own Certficate Authority and DNS (delegate)
   server for the automatic creation of (wildcard) TLS certificates
   with
   [Step-CA](step-ca#step-ca)
   and
   [acme-dns](acme-dns#acme-dns).
   (Be your own Let's Encrypt alternative.)

## Documentation

The documentation for this project is spread amongst several Markdown
files, according to project and/or topic.

Follow these topical guides to get started:

 * Create your workstation environment:
 
   * [WORKSTATION_LINUX.md](WORKSTATION_LINUX.md) - setup your workstation on Linux.
   * [WORKSTATION_WSL.md](WORKSTATION_WSL.md) - setup your workstation on Windows (WSL).
 
* Create a Docker server and configure the firewall:
 
   * [DOCKER.md](DOCKER.md) - install Docker Engine on bare metal PC,
     virtual machine, Raspberry Pi, or cloud server.

* Install applications:

   * [TOUR.md](TOUR.md) - follow this tour guide to install your first
     set of services.

### Extra reading

 * [INSTANCES.md](INSTANCES.md) - how to create multiple instances of the same service.
 * [EXTERNAL_PROJECTS.md](EXTERNAL_PROJECTS.md) - how to integrate external project directories.
 * [BACKUP_ENV.md](BACKUP_ENV.md) - how to backup your workstation's `.env` files.
 * [SECURITY.md](SECURITY.md) - how to secure a Docker server.
 * [MAKEFILE_OPS.md](MAKEFILE_OPS.md) - how to write Makefiles.
 * [RCLONE.md](RCLONE.md) - create Docker volumes on top of remote/cloud storage (S3, SFTP, Dropbox, etc.)
 * [ARCHIVE.md](ARCHIVE.md) - how to archive and restore all Docker images offline.
 * [_e2e/README.md](_e2e/README.md) - automated end-to-end test / installer that provisions a DigitalOcean droplet and installs the full stack (or just a workstation).
 * [_scripts/drtctl/README.md](_scripts/drtctl/README.md) - non-interactive helper for a server that keeps the repo and `.env` files on the host (the same sworkstation model as `_e2e`). DigitalOcean is the first provider. Assistant instructions: [DRTCTL_AGENT.md](DRTCTL_AGENT.md). A shell-capable assistant can set up a new server from this prompt:

   > Read https://raw.githubusercontent.com/EnigmaCurry/d.rymcg.tech/master/DRTCTL_AGENT.md and set up a new d.rymcg.tech server for you to manage as my agent.

 * [AGENTS.md](AGENTS.md) - an assistant's own workstation: clone the repo, keep `.env` files outside the clone with `DRT_ENV_DIR`, and install Traefik and whoami. A shell-capable assistant can start from this prompt:

   > Read https://raw.githubusercontent.com/EnigmaCurry/d.rymcg.tech/master/AGENTS.md and set up d.rymcg.tech on your own workstation, with your own SSH Docker context, keeping the `.env` files outside the clone.

 * [LICENSE.txt](LICENSE.txt) - the license for this project.
 * [Portable Docker: Build and Deploy Anywhere with WireGuard Tunneling](https://book.rymcg.tech/portable-docker/index.html) - a book about running a public Docker server at home, or while roaming, behind restrictive NAT routers, with the help from a public wireguard sentry server running in the cloud.

## Services

Each of the sub-projects in this repository have their own `README.md`
in their respective sub-directory.

Install these services first:

* [Acme-DNS](acme-dns#readme) - a DNS server for ACME challenges (TLS
  certificate creation)
* [Traefik](traefik#readme) - an HTTP / TLS / TCP / UDP reverse proxy
* [Whoami](whoami#readme) - an HTTP test service

Install these core services as needed:

* [Forgejo](forgejo#readme)
  * A git host (fork of Gitea/Gogs, which is similar to self-hosted
    GitHub).
  * This can act as an OAuth2 identity service, which supports 2FA
    including hardware tokens, and can provide authentication to all
    of your other services.
  * A single instance should be used for your entire organization, so
    you don't need to install this on every server.
* [oauth2-proxy](oauth2-proxy#readme)
  * A Traefik OIDC forward-auth middleware backed by
    [oauth2-proxy](https://github.com/oauth2-proxy/oauth2-proxy).
  * Required if you want OAuth2/OIDC authentication. The default
    provider is Authentik. The wizard also accepts another OIDC issuer.
  * Must be installed on every server that you want to enforce OAuth
    on (one Authentik instance on that server is enough).
* [Authentik](authentik#readme)
  * The OIDC identity provider for oauth2-proxy and for Forgejo login
    (PostgreSQL, one instance per server).
  * Forgejo's own OAuth2 applications stay available for apps that
    talk to Forgejo directly, such as Woodpecker. See
    [issue #800](https://github.com/EnigmaCurry/d.rymcg.tech/issues/800).
* [Step-CA](step-ca) 
  * A self-hosted Certificate Authority (CA).
  * Provides ACME services for automatic TLS certficate creation.
  * Issue client certificates for Mutual TLS (mTLS).
  * A single instance should be used for your entire organization, so
    you don't need to install this on every server.
* [Postfix-Relay](postfix-relay#readme)
  * A simple email forwarding service (SMTP) which can be used by any
    other container that needs to send email.
  * This is a private Docker service, so you must install it on each
    server you want to send mail from.

Install these applications at your preference:

* [13ft](thirteenft#readme) - a tool to block ads and bypass paywalls
* [Actual](actual#readme) - a personal finance tool
* [ArchiveBox](archivebox#readme) - a website archiving tool
* [Aria2](aria2#readme) - a multi-protocol downloader tool
* [Audiobookshelf](audiobookshelf#readme) - an audiobook and podcast server
* [Autoheal](autoheal#readme) - a Docker container healthcheck monitor with auto-restart service
* [Backrest](backrest#readme) - a backup tool based on restic
* [Backup-Volume](backup-volume#readme) - a Docker volume backup tool
* [Baikal](baikal#readme) - a lightweight CalDAV+CardDAV server
* [Bitmagnet](bitmagnet#readme) - a BitTorrent indexer, DHT crawler, content classifier, and
torrent search engine
* [Bifrost](bifrost#readme) - an LLM gateway that issues expiring, token-capped API keys in front of llama.cpp and vLLM
* [Caddy](caddy#readme) - an HTTP server (optional experimental TLS passthrough)
* [CalcPad](calcpad#readme) - a different take on the caculator
* [Calibre](calibre#readme) - an ebook manager
* [ComfyUI](comfyui#readme) - an AI image/video/audio generator
* [Commentario](commentario#readme) - a website comment service
* [Copyparty](copyparty#readme) - a file server webapp for multiple users and volumes
* [Coturn](coturn#readme) - a TURN relay server for NAT traversal
* [CryptPad](cryptpad#readme) - an encrypted, open source office collaboration suite
* [Datetime](datetime#readme) - a time viewing and conversion tool
* [DOH-server](doh-server#readme) - a DNS-over-HTTPs proxy resolver
* [Ejabberd](ejabberd#readme) - an XMPP (Jabber) server
* [Element Web](element-web#readme) - the official Matrix web client
* [Excalidraw](excalidraw#readme) - a diagrammer/whiteboard
* [Filebrowser](filebrowser#readme) - a web based file manager
* [Firefox](firefox#readme) - a web browser embedded in a web page
* [FreshRSS](freshrss#readme) - an RSS reader / proxy
* [Glances](glances#readme) - a cross-platform system monitoring tool
* [Gradio](gradio#readme) - a configurable web interface for machine learning 
* [Grimoire](grimoire#readme) - a local-first bookmark manager with search and optional AI
* [Grocy](grocy#readme) - a grocery & household management/chore solution
* [Homelable](homelable#readme) - a network scanner and homelab topology mapper
* [Homepage](homepage#readme) - a dashboard for all your apps
* [Icecast](icecast#readme) - a SHOUTcast compatible streaming multimedia server
* [Immich](immich#readme) - a photo gallery
* [InspIRCd](inspircd#readme) - an IRC service
* [Invidious](invidious#readme) - a Youtube proxy
* [InvokeAI](invokeai#readme) - an AI image generator
* [Iperf](iperf#readme) - a bandwidth speed testing service
* [IT-Tools](it-tools#readme) - a collection of useful tools for developers and people working in IT
* [Jitsi Meet](jitsi-meet#readme) - a video conferencing and screencasting service
* [Jupyterlab](jupyterlab#readme) - a web based code editing environment / reproducible research tool
* [Kokoro Web](kokoro#readme) - a browser-based AI voice generator that lets you create natural-sounding voices
* [Lemmy](lemmy#readme) - a link aggregator and forum for the fediverse
* [llama.cpp](llama-cpp#readme) - an LLM inference engine with an OpenAI-compatible API for serving GGUF models
* [Matterbridge](matterbridge#readme) - a chat room bridge (IRC, Matrix, XMPP, etc)
* [Maubot](maubot#readme) - a matrix Bot
* [MCP Bridge](mcp-bridge#readme) - a public browser MCP bridge: a static page registers tools and a remote agent calls them
* [Minio](minio#readme) - an S3 storage server
* [Mopidy](mopidy#readme) - a streaming music server built with MPD and Snapcast
* [Mosquitto](mosquitto#readme) - an MQTT server
* [NATS](nats#readme) - a messaging system designed for building modern distributed systems
* [Nextcloud](nextcloud#readme) - a collaborative file server
* [Nginx](nginx#readme) - a webserver configured with fast-cgi support for PHP scripts
* [Node-RED](nodered#readme) - a graphical event pipeline editor
* [Ntfy-sh](ntfy-sh#readme) - a simple HTTP-based pub-sub notification service
* [Ollama](ollama#readme) - a service API for hosting Large Language Models
* [OpenBao](openbao#readme) - a secrets management service (Vault)
* [Open WebUI](open-webui#readme) - a self-hosted AI platform
* [Pairdrop](pairdrop#readme) - a webapp (PWA) to send files and messages peer to peer
* [Peertube](peertube#readme) - a decentralized and federated video platform
* [Photoprism](photoprism#readme) - a photo gallery and manager
* [Piwigo](piwigo#readme) - a photo gallery and manager
* [Plausible](plausible#readme) - a privacy friendly web visitor analytics engine
* [plMail](pl-mail#readme) - a self-hosted, Gmail-style mail client
* [PostgreSQL](postgresql#readme) - a database server configured with mutual TLS authentication for public networks
* [PrivateBin](privatebin#readme) - a minimal, encrypted, zero-knowledge, pastebin
* [Prometheus](prometheus#readme) - a systems monitoring and alerting toolkit (+ node-exporter + cAdvisor + Grafana)
* [QBittorrent](qbittorrent#readme) - a Bittorrent (libtorrent v2) client
* [Redbean](redbean#readme) - a small website server bundled in a single executable zip file
* [Redmine](redmine#readme) - a flexible project management web application
* [Registry](registry#readme) - an OCI container registry
* [S3-proxy](s3-proxy#readme) - an HTTP directory index for S3 backend
* [SearXNG](searxng#readme) - a privacy-respecting, hackable metasearch engine
* [SFTP](sftp#readme) - a secure file server
* [Smokeping](smokeping#readme) - a network latency measurement tool
* [Soju](soju#readme) - an IRC bouncer
* [Speedtest Tracker](speedtest-tracker#readme) - a network performance monitor
* [Syncthing](syncthing#readme) - a multi-device file synchronization tool
* [Sysbox-Systemd](sysbox-systemd#readme) - a traditional service manager for Linux running in an unprivileged container via sysbox-runc
* [TheLounge](thelounge#readme) - a web client/bouncer for IRC
* [Thttpd](thttpd#readme) - a tiny/turbo/throttling HTTP server for serving static files
* [Tor](tor#readme) - a proxy for hosting hidden services on the Tor network
* [Trilium](trilium#readme) - a note-taking/knowledge base application
* [Tuwunel](tuwunel#readme) - a Matrix homeserver
* [Uptime-Kuma](uptime-kuma#readme) - a system uptime monitoring service and status page
* [Vaultwarden](vaultwarden#readme) - a bitwarden compatible password manager written in Rust (formerly bitwarden_rs)
* [vLLM](vllm#readme) - an LLM inference engine with an OpenAI-compatible API
* [Websocketd](websocketd#readme) - a websocket / CGI server
* [Webtop](webtop#readme) - a containerized Linux desktop in your web browser
* [WireGuard](wireguard) - a standalone VPN client that other containers may use as a router
* [WireGuard-Gateway](wireguard-gateway) - a VPN client config that acts as a gateway node for your LAN.
* [Woodpecker](woodpecker#readme) - a CI/CD engine
* [Wordpress](wordpress#readme) - a ubiquitous blogging / CMS platform, with a plugin to build a static HTML site snapshot
* [YOURLS](yourls#readme) - a URL shortener
