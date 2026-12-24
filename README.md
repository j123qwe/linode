# Linode Operations

A terminal UI for managing Linodes, written in plain bash (3.2 or later, so it runs on macOS and Linux).

    ./run.sh

Press `?` inside the app for all keys, or `a` for a menu of every action.

| Key | Action |
| --- | --- |
| `↑` `↓`, `space`, `*` | Move, select one, select all listed |
| `/` | Filter the list |
| `enter` | View details |
| `c` | Create instances |
| `s` / `x` / `d` | Start / stop / terminate the selected instances |
| `S` / `X` / `D` | Start / stop / terminate **all** instances in the environment |
| `o` | Connect using SSH |
| `i` | Create an Ansible inventory in **tmp** |
| `e` / `r` / `q` | Switch environment / refresh / quit |

Set `NO_COLOR=1` to turn colors off.

# Requirements

 - `curl` and `jq`
 - A [Linode](https://www.linode.com/) account
 - A [Linode Personal Access Token](https://www.linode.com/docs/guides/getting-started-with-the-linode-api/)
	 - Read/write access to Linodes, and to Domains if you use DNS records
	 - Read access to StackScripts, Images and Firewalls
 - One or more Linode firewalls defined
 - An SSH key
	 - Public key loaded into Linode
	 - Private key stored in **keys** directory
 - A .env file, see below

## .env

Settings live in a .env file in the root of the script directory. Start from the example:

    cp .env.example .env
    chmod 600 .env

`ENVIRONMENTS` lists the environments to choose from. Each one has its own settings, prefixed with its name in capitals (`my-lab` becomes `MY_LAB_`):

| Setting | Meaning | If not set |
| --- | --- | --- |
| `<NAME>_TOKEN` | Linode API token | **Required** |
| `<NAME>_USERNAME` | Your cloud.linode.com login, not a Linux user such as root. The SSH keys saved in that profile are added to new instances | No SSH keys are added, only the root password works |
| `<NAME>_SSH_KEY` | Path to the private SSH key | Connecting from the app does not work |
| `<NAME>_DOMAIN` | Domain for DNS records. It must exist in your Linode account, its ID is looked up for you | DNS records are not created or deleted |
| `<NAME>_DNS_TTL` | TTL of the DNS records in seconds | Linode's default TTL is used |
| `<NAME>_DEFAULT_REGION`, `_DEFAULT_TYPE`, `_DEFAULT_IMAGE` | Preselected when creating instances | You choose them in the form each time |

Only `ENVIRONMENTS` and `<NAME>_TOKEN` are required. To skip an optional setting, comment it out with `#`, leave its value empty, or delete the line:

    # PERSONAL_DOMAIN=lab.example.com
    PERSONAL_DNS_TTL=

Don't leave the example values in place for settings you don't use. They are treated as real values, so with a made-up domain DNS records can't be managed and bulk create stops.

The .env file holds API tokens and is ignored by git.

### Moving from .variables

Older versions used a .variables file, which is no longer read. Its columns map to these settings, in order: environment name (add it to `ENVIRONMENTS`), `USERNAME`, `SSH_KEY`, `TOKEN`, StackScript ID (no longer needed), `DOMAIN`, domain ID (no longer needed), `DNS_TTL`, `DEFAULT_REGION`, `DEFAULT_TYPE`, `DEFAULT_IMAGE`.

## .protected

Linode IDs listed in the .protected file (one per line) are marked with ◆ and are never terminated.

## StackScript

If your Linode account has StackScripts, the create form lists them, along with the option not to use one. Without any, the form skips this step. Public StackScripts from other users are not listed.

Fields the StackScript declares are handled like this:

 - `hostname` is filled in with the name of each instance
 - Fields with a default use that default
 - You are asked for all other fields

To have the hostname set, a StackScript should start with the following:

    #!/bin/bash
    set -ev
    #<UDF name="hostname" label="Hostname">
    # HOSTNAME=
    # Hostname setup
    hostnamectl hostname $HOSTNAME

## Bulk Create

Bulk Linodes can be created using the following syntax:

    ./run.sh ENVIRONMENT REGION TYPE IMAGE LABEL REPLICAS [PASSWORD] [STACKSCRIPT_ID]

Example:

    ./run.sh Personal us-west g6-standard-1 linode/ubuntu22.04 lab 2 PaSs312!

Note: The password has to meet the Linode complexity requirements. A random password will be created if omitted, or if given as `""`.

Bulk create only runs a StackScript if you add its ID, which is shown in the list in the create form. If `<NAME>_DOMAIN` is set but not found in your account, nothing is created.
