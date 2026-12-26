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
| `e` / `n` / `E` | Switch / add / edit environment |
| `r` / `q` | Refresh / quit |

Set `NO_COLOR=1` to turn colors off.

## Connecting

`o`, or the question after creating an instance, opens an SSH session as root. The app waits until the instance is running and SSH answers, which takes about a minute for a new instance. Press `esc` to stop waiting. When you exit the session you are back in the app.

# Requirements

 - `curl` and `jq`
 - A [Linode](https://www.linode.com/) account
 - A [Linode Personal Access Token](https://www.linode.com/docs/guides/getting-started-with-the-linode-api/)
	 - Read/write access to Linodes, and to Domains if you use DNS records
	 - Read access to StackScripts, Images and Firewalls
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

## Bulk Create

Bulk Linodes can be created using the following syntax:

    ./run.sh ENVIRONMENT REGION TYPE IMAGE LABEL REPLICAS [PASSWORD] [STACKSCRIPT_ID] [DOMAIN]

Example:

    ./run.sh Personal us-west g6-standard-1 linode/ubuntu22.04 lab 2 PaSs312!

Note: The password has to meet the Linode complexity requirements. A random password will be created if omitted, or if given as `""`.

Bulk create only runs a StackScript if you add its ID, which is shown in the list in the create form, and only creates DNS records if you add a domain. Use `""` to skip a value:

    ./run.sh Personal us-west g6-standard-1 linode/ubuntu22.04 lab 2 "" "" lab.example.com

If the StackScript or domain is not found in your account, nothing is created.
