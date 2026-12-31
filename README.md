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
| `k` | Start or stop a SOCKS proxy through the highlighted instance |
| `i` | Create an Ansible inventory in **tmp** |
| `t` | View, upload and delete StackScripts |
| `e` / `n` / `E` | Switch / add / edit environment |
| `r` / `q` | Refresh / quit |

Set `NO_COLOR=1` to turn colors off.

## Connecting

`o`, or the question after creating an instance, opens an SSH session as root. The app waits until the instance is running and SSH answers, which takes about a minute for a new instance. Press `esc` to stop waiting. When you exit the session you are back in the app.

## SOCKS proxy

`k` starts a SOCKS proxy through the highlighted instance, which must be running. You are asked for the local port, 1080 by default. The proxy only accepts connections from your own computer, and its port is shown at the top of the screen.

Point a browser or tool at `localhost:1080` to use it, for example:

    curl --socks5-hostname localhost:1080 https://ifconfig.me

Proxies run in the background while you use the app, one per instance. Press `k` on the same instance to stop its proxy. Quitting the app stops all of them.

# Requirements

 - `curl` and `jq`
 - A [Linode](https://www.linode.com/) account
 - A [Linode Personal Access Token](https://www.linode.com/docs/guides/getting-started-with-the-linode-api/)
	 - Read/write access to Linodes, and to Domains if you use DNS records
	 - Read access to StackScripts, Images and Firewalls. Read/write access to StackScripts to upload or delete them
 - Optional: one or more Linode firewalls. New instances get no firewall unless you choose one
 - An SSH key
	 - Public key loaded into Linode
	 - Private key stored in **keys** directory
 - A .env file, see below

## .env

Settings live in a .env file in the root of the script directory. When there is none, `./run.sh` opens a setup screen that creates it. Press `n` in the app to add more environments later.

Press `E` to change an environment, including its name. Backspace clears a setting. Only the settings you change are rewritten, so your own comments and any other lines in the file stay as they are. A comment at the end of a changed line is removed. Renaming an environment rewrites all of its settings with the new prefix.

To write the file by hand, start from the example:

    cp .env.example .env
    chmod 600 .env

`ENVIRONMENTS` lists the environments to choose from. Each one has its own settings, prefixed with its name in capitals (`my-lab` becomes `MY_LAB_`):

| Setting | Meaning | If not set |
| --- | --- | --- |
| `<NAME>_TOKEN` | Linode API token | **Required** |
| `<NAME>_USERNAME` | Your cloud.linode.com login, not a Linux user such as root. The SSH keys saved in that profile are added to new instances | No SSH keys are added, only the root password works |
| `<NAME>_SSH_KEY` | Path to the private SSH key | Connecting from the app does not work |
| `<NAME>_DNS_TTL` | TTL of the DNS records in seconds | Linode's default TTL is used |
| `<NAME>_DEFAULT_REGION`, `_DEFAULT_TYPE`, `_DEFAULT_IMAGE` | Preselected when creating instances | You choose them in the form each time |

Only `ENVIRONMENTS` and `<NAME>_TOKEN` are required. To skip an optional setting, comment it out with `#`, leave its value empty, or delete the line:

    # PERSONAL_DNS_TTL=30
    PERSONAL_DEFAULT_REGION=

Don't leave the example values in place for settings you don't use. They are treated as real values.

The .env file holds API tokens and is ignored by git.

### Moving from .variables

Older versions used a .variables file, which is no longer read. Its columns map to these settings, in order: environment name (add it to `ENVIRONMENTS`), `USERNAME`, `SSH_KEY`, `TOKEN`, StackScript ID (no longer needed), domain and domain ID (no longer needed), `DNS_TTL`, `DEFAULT_REGION`, `DEFAULT_TYPE`, `DEFAULT_IMAGE`.

## .protected

Linode IDs listed in the .protected file (one per line) are marked with ◆ and are never terminated.

## DNS records

To create DNS records for new instances, open the DNS records row in the create form and choose one of the domains in your Linode account.

When an instance is terminated, all domains in the account are checked, and A records that match both its name and its IPv4 address are deleted.

A `<NAME>_DOMAIN` setting from an earlier version is ignored.

## StackScript

If your Linode account has StackScripts, the create form lists them, and none is used unless you choose one. Without any, the form skips this step. Public StackScripts from other users are not listed.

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

### Managing StackScripts

Press `t`, or choose StackScripts in the actions menu, to view, upload and delete the StackScripts in the account of the current environment.

Upload offers the `.sh` files in the script directory, or any other path. New StackScripts are private. If the account already has a StackScript with that name, you can replace its content, which keeps its ID and other settings.

`rke2-stackscript.sh` is a StackScript that sets up a single node RKE2 cluster. It needs an Ubuntu or Debian image and a plan with at least 4 GB of memory, 8 GB is recommended.

## Bulk Create

Bulk Linodes can be created using the following syntax:

    ./run.sh ENVIRONMENT REGION TYPE IMAGE LABEL REPLICAS [PASSWORD] [STACKSCRIPT_ID] [DOMAIN]

Example:

    ./run.sh Personal us-west g6-standard-1 linode/ubuntu22.04 lab 2 PaSs312!

Note: The password has to meet the Linode complexity requirements. A random password will be created if omitted, or if given as `""`.

Bulk create only runs a StackScript if you add its ID, which is shown in the list in the create form, and only creates DNS records if you add a domain. Use `""` to skip a value:

    ./run.sh Personal us-west g6-standard-1 linode/ubuntu22.04 lab 2 "" "" lab.example.com

If the StackScript or domain is not found in your account, nothing is created.
