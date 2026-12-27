# infra-scripts

Reusable, environment-agnostic scripts and automation tools for setting up infrastructure.

See [AGENTS.md](AGENTS.md) for repository conventions (config templates vs. gitignored local overrides, parameterization rules, and verification standards).

## Modules

| Module | Description |
| --- | --- |
| [ubuntu-autoinstall-iso/](ubuntu-autoinstall-iso/) | Builds a bootable, unattended Ubuntu Server installer ISO (hybrid BIOS/UEFI) for USB or Intel AMT IDER bare-metal deployment. |
