# Jitsi Meet

[Jitsi Meet](https://github.com/jitsi/docker-jitsi-meet) is an open source video
conferencing and screencasting service.

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

## Configuration

Run `make config` and answer the questions. 

## Port mapping

The website is proxied via Traefik, but the video bridge is directly port mapped
to the Docker host on UDP port 10000, so you must open this port on your
firewall accordingly.

The config will ask you to enter a TURN server, but this is not
critical as it will work without one as long as participants can reach
the JVB server on UDP port 10000.

## Start

Run `make install`

The default suggested config requires authentication to create meetings, but
will allow guests to join if they know the URL. If you enabled this
authentication, you will need to create at least one user account to start the
meeting:

```
make user
```

This will print the password you need to enter to become the Host, otherwise
guests will be left waiting until the Host arrives.

Run `make open` to open the website in your browser.
