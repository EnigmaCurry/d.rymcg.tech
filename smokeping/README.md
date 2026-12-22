# Smokeping

[Smokeping](https://oss.oetiker.ch/smokeping/) is a network latency
measurement tool

This is a [d.rymcg.tech](https://github.com/EnigmaCurry/d.rymcg.tech) project. If you are new to d.rymcg.tech, read the [main README.md](../README.md) first.

## Setup

```
make config
make install
make open
```

Smokeping is preconfigured to ping several DNS providers and other
corporate sites. To use your own targets, edit them in the volume:
`/config/Targets` and then `make restart`.

Wait about 10 minutes for the first data to show up in the interface.
