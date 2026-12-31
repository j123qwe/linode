#!/bin/bash
#<UDF name="hostname" label="Hostname">
# HOSTNAME=
#
# Linode StackScript: bootstraps a single node RKE2 cluster.
#
#   Images: Ubuntu 22.04 or later, Debian 12 or later
#   Plan:   4 GB of memory minimum, 8 GB recommended
#
# Everything is installed at its latest version at the time the Linode is
# created. Progress is logged to /var/log/stackscript.log. If the updates include
# a new kernel, the Linode reboots once when the script has finished.

set -Eeuo pipefail

LOG=/var/log/stackscript.log
touch "$LOG" && chmod 600 "$LOG"
exec > >(tee -a "$LOG") 2>&1
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND (see $LOG)"' ERR

# StackScripts run without a login environment
export HOME=/root
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

step() { printf '\n=== %s === %s\n' "$(date +%T)" "$*"; }
die()  { echo "ERROR: $*"; exit 1; }

# retry ATTEMPTS COMMAND...   Waits 5 seconds between attempts
retry() {
  local attempts=$1 n=1; shift
  until "$@"; do
    [ "$n" -lt "$attempts" ] || { echo "Gave up after $n attempts: $*"; return 1; }
    n=$((n + 1)); sleep 5
  done
}

fetch() { curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors "$@"; }
apt()   { apt-get -y -o DPkg::Lock::Timeout=600 \
            -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"; }

# github_latest REPO   Prints the tag of the latest release. Follows the redirect
# instead of using the API, which has a low rate limit
github_latest() {
  local url
  url=$(fetch -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest")
  echo "${url##*/}"
}

# github_tool REPO TAG ARCHIVE CHECKSUMS BINARY
# Installs BINARY from a release archive after verifying its checksum
github_tool() {
  local base="https://github.com/$1/releases/download/$2" dir="$WORK/$5"
  mkdir -p "$dir"
  fetch -o "$dir/$3" "$base/$3"
  fetch -o "$dir/sums" "$base/$4"
  (cd "$dir" && awk -v f="$3" '$2 == f || $2 == "*" f' sums > sum && [ -s sum ] && sha256sum -c sum)
  tar -xzf "$dir/$3" -C "$dir" "$5"
  install -m 0755 "$dir/$5" "/usr/local/bin/$5"
}

# run_installer URL [COMMAND...]   Downloads completely before running anything
run_installer() {
  local url=$1 file; shift
  file=$(mktemp -p "$WORK")
  fetch -o "$file" "$url"
  "$@" bash "$file"
}

# chart RELEASE REPO_URL NAMESPACE   Installs the latest chart, values on stdin
chart() {
  helm upgrade --install "$1" "$1" --repo "$2" --namespace "$3" --create-namespace \
    --wait --timeout 15m --values -
}

# ------------------------------------------------------------------ Checks ---

[ "$(id -u)" -eq 0 ] || die "run this as root"
[ "$(uname -m)" = x86_64 ] || die "only x86_64 is supported"
command -v apt-get >/dev/null || die "use an Ubuntu or Debian image"
[ "$(awk '/^MemTotal/ {print int($2 / 1024)}' /proc/meminfo)" -ge 3500 ] ||
  die "at least 4 GB of memory is needed, choose a larger plan"

# ---------------------------------------------------------------- Hostname ---

step "Hostname"
hostnamectl set-hostname "$HOSTNAME"
sed -i '/^127\.0\.1\.1[[:space:]]/d' /etc/hosts
echo "127.0.1.1 $HOSTNAME" >> /etc/hosts
if [ -d /etc/cloud/cloud.cfg.d ]; then
  echo "preserve_hostname: true" > /etc/cloud/cloud.cfg.d/99-hostname.cfg
fi

# Kubernetes only allows lowercase letters, digits, - and . in node names,
# Linode labels also allow capitals and _
NODE_NAME=$(tr 'A-Z_' 'a-z-' <<< "$HOSTNAME")

# ----------------------------------------------------------------- Patches ---

step "System updates"
retry 5 apt update
apt dist-upgrade
apt install ca-certificates curl git jq nftables openssl tar

# ----------------------------------------------------------------- Network ---

# The address on the default route is the public one, unless the Linode is in a
# VPC behind 1:1 NAT
NODE_IP=$(ip -4 -j route get 1.1.1.1 | jq -r '.[0].prefsrc')
IFACE=$(ip -4 -j route get 1.1.1.1 | jq -r '.[0].dev')
PUBLIC_IP=$NODE_IP
if [[ $NODE_IP =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]; then
  PUBLIC_IP=$(fetch -4 https://api.ipify.org)
fi
[[ $PUBLIC_IP =~ ^[0-9]+(\.[0-9]+){3}$ ]] || die "could not find the public IP"
GRAFANA_HOST="grafana.${PUBLIC_IP}.nip.io"
GRAFANA_HOSTS=$GRAFANA_HOST

# With a public IPv6 address the cluster becomes dual-stack, otherwise it is IPv4
# only. A nip.io name resolves to one address, so IPv6 gets its own name, in which
# the colons are written as dashes.
NODE_IPS=$NODE_IP
CLUSTER_CIDR=10.42.0.0/16
SERVICE_CIDR=10.43.0.0/16
IPV6=false
GRAFANA_HOST6=""
TLS_SAN6=""
PUBLIC_IP6=$( (ip -6 -j route get 2606:4700:4700::1111 2>/dev/null || true) | jq -r '.[0].prefsrc // empty')
if [[ $PUBLIC_IP6 =~ ^[23][0-9a-f]{3}:[0-9a-f:]+$ ]]; then
  IPV6=true
  GRAFANA_HOST6="grafana.${PUBLIC_IP6//:/-}.nip.io"
  GRAFANA_HOSTS+=", $GRAFANA_HOST6"
  NODE_IPS+=",$PUBLIC_IP6"
  TLS_SAN6="  - \"$PUBLIC_IP6\""
  CLUSTER_CIDR+=",fd00:42::/56"
  SERVICE_CIDR+=",fd00:43::/112"
else
  PUBLIC_IP6=""
fi
echo "Node IP: $NODE_IPS ($IFACE), public IP: $PUBLIC_IP ${PUBLIC_IP6:-(no IPv6)}"

# ---------------------------------------------------------------- CLI tools ---

step "GitHub CLI"
install -d -m 0755 /etc/apt/keyrings
fetch -o /etc/apt/keyrings/githubcli.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg
chmod 644 /etc/apt/keyrings/githubcli.gpg
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
  > /etc/apt/sources.list.d/github-cli.list
retry 5 apt update
apt install gh

step "Copilot CLI"
run_installer https://gh.io/copilot-install

step "Claude CLI"
run_installer https://claude.ai/install.sh
# Claude updates itself in ~/.local/bin, which is not in root's PATH
ln -sfn /root/.local/bin/claude /usr/local/bin/claude

step "Kubernetes tools"
run_installer https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4

tag=$(github_latest derailed/k9s)
github_tool derailed/k9s "$tag" k9s_Linux_amd64.tar.gz checksums.sha256 k9s

tag=$(github_latest ahmetb/kubectx)
github_tool ahmetb/kubectx "$tag" "kubens_${tag}_linux_x86_64.tar.gz" checksums.txt kubens

tag=$(github_latest fluxcd/flux2)
github_tool fluxcd/flux2 "$tag" "flux_${tag#v}_linux_amd64.tar.gz" "flux_${tag#v}_checksums.txt" flux

tag=$(github_latest cilium/cilium-cli)
github_tool cilium/cilium-cli "$tag" cilium-linux-amd64.tar.gz cilium-linux-amd64.tar.gz.sha256sum cilium

# --------------------------------------------------------------- Host setup ---

step "Host settings"
swapoff -a
sed -i -E 's/^([^#].*[[:space:]]swap[[:space:]].*)$/# \1/' /etc/fstab

cat > /etc/sysctl.d/90-kubernetes.conf <<SYSCTL
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288
SYSCTL
# Kubernetes turns on forwarding, after which the kernel ignores router
# advertisements and loses its IPv6 default route. 2 keeps them. The value is 0
# when systemd-networkd handles them itself, which is not affected.
if [ "$IPV6" = true ] && [ "$(cat "/proc/sys/net/ipv6/conf/$IFACE/accept_ra")" != 0 ]; then
  echo "net.ipv6.conf.$IFACE.accept_ra = 2" >> /etc/sysctl.d/90-kubernetes.conf
fi
sysctl -q -p /etc/sysctl.d/90-kubernetes.conf

# ufw drops pod traffic, so it can't be combined with Cilium
if command -v ufw >/dev/null; then ufw --force disable; fi

# With one node, nothing outside needs the node-to-node ports. Most of them ask
# for credentials, but the node exporter (9100), Cilium metrics (9963, 9964) and
# VXLAN (8472) do not. SSH, HTTP(S) and the Kubernetes API (6443) stay open.
cat > /etc/rke2-node-ports.nft <<NFT
table inet rke2_node_ports
delete table inet rke2_node_ports
table inet rke2_node_ports {
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "$IFACE" tcp dport { 2379-2381, 4240, 4244, 9100, 9345, 9963-9964, 10250 } drop
    iifname "$IFACE" udp dport 8472 drop
  }
}
NFT
cat > /etc/systemd/system/rke2-node-ports.service <<UNIT
[Unit]
Description=Block RKE2 node-to-node ports on the public interface
Before=rke2-server.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/rke2-node-ports.nft

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now rke2-node-ports.service

# -------------------------------------------------------------------- RKE2 ---

step "RKE2"
# The bundled CNI, kube-proxy and ingress controller are turned off. Cilium and
# Traefik are installed from their own charts below to get the latest versions.
mkdir -p /etc/rancher/rke2
cat > /etc/rancher/rke2/config.yaml <<CONFIG
node-name: "$NODE_NAME"
node-ip: "$NODE_IPS"
cluster-cidr: "$CLUSTER_CIDR"
service-cidr: "$SERVICE_CIDR"
tls-san:
  - "$PUBLIC_IP"
  - "$NODE_NAME"
$TLS_SAN6
write-kubeconfig-mode: "0600"
cni: none
disable-kube-proxy: true
ingress-controller: none
CONFIG
run_installer https://get.rke2.io env INSTALL_RKE2_CHANNEL=latest
systemctl enable rke2-server.service
# Don't block: the node only becomes ready once Cilium is installed
systemctl start --no-block rke2-server.service

# kubectl from RKE2 always has the same version as the cluster, also after upgrades
ln -sfn /var/lib/rancher/rke2/bin/kubectl /usr/local/bin/kubectl
mkdir -p -m 700 /root/.kube
ln -sfn /etc/rancher/rke2/rke2.yaml /root/.kube/config
grep -qxF "alias k='kubectl'" /root/.bashrc 2>/dev/null || echo "alias k='kubectl'" >> /root/.bashrc

echo "Waiting for the Kubernetes API"
node_exists() { kubectl get node "$NODE_NAME" >/dev/null 2>&1; }
retry 180 node_exists

# ------------------------------------------------------------------ Cilium ---

step "Cilium"
chart cilium https://helm.cilium.io kube-system <<VALUES
kubeProxyReplacement: true
k8sServiceHost: 127.0.0.1
k8sServicePort: 6443
ipam:
  mode: kubernetes
ipv6:
  enabled: $IPV6
operator:
  replicas: 1
VALUES
cilium status --wait --wait-duration 10m
kubectl wait node "$NODE_NAME" --for=condition=Ready --timeout=10m

# ----------------------------------------------------------------- Storage ---

step "Local path provisioner"
tag=$(github_latest rancher/local-path-provisioner)
fetch -o "$WORK/local-path.yaml" \
  "https://raw.githubusercontent.com/rancher/local-path-provisioner/$tag/deploy/local-path-storage.yaml"
kubectl apply -f "$WORK/local-path.yaml"
kubectl annotate storageclass local-path storageclass.kubernetes.io/is-default-class=true --overwrite
kubectl -n local-path-storage rollout status deployment/local-path-provisioner --timeout=10m

# ----------------------------------------------------------------- Traefik ---

step "Traefik"
# There is no load balancer, so Traefik takes ports 80 and 443 of the node. Two
# pods can't share those ports, so updates stop the old pod first.
chart traefik https://traefik.github.io/charts traefik <<VALUES
service:
  spec:
    type: ClusterIP
updateStrategy:
  type: RollingUpdate
  rollingUpdate:
    maxSurge: 0
    maxUnavailable: 1
ports:
  web:
    hostPort: 80
    http:
      redirections:
        entryPoint:
          to: websecure
          scheme: https
          permanent: true
  websecure:
    hostPort: 443
VALUES

# ------------------------------------------------------------ cert-manager ---

step "cert-manager"
chart cert-manager https://charts.jetstack.io cert-manager <<VALUES
crds:
  enabled: true
VALUES
cat > "$WORK/issuer.yaml" <<ISSUER
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: selfsigned
spec:
  selfSigned: {}
ISSUER
# The webhook can need a moment before it accepts requests
retry 24 kubectl apply -f "$WORK/issuer.yaml"
kubectl wait clusterissuer/selfsigned --for=condition=Ready --timeout=5m

# --------------------------------------------------- kube-prometheus-stack ---

step "kube-prometheus-stack"
# There is no kube-proxy, and RKE2 only serves the metrics of the other three
# components on localhost. Without turning them off, their alerts always fire.
chart kube-prometheus-stack https://prometheus-community.github.io/helm-charts monitoring <<VALUES
kubeProxy:
  enabled: false
kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false
prometheus:
  prometheusSpec:
    retention: 10d
    retentionSize: 10GB
    storageSpec:
      volumeClaimTemplate:
        spec:
          accessModes: [ReadWriteOnce]
          resources:
            requests:
              storage: 15Gi
grafana:
  persistence:
    enabled: true
    size: 5Gi
  deploymentStrategy:
    type: Recreate
  grafana.ini:
    server:
      root_url: https://$GRAFANA_HOST
  ingress:
    enabled: true
    ingressClassName: traefik
    annotations:
      cert-manager.io/cluster-issuer: selfsigned
      cert-manager.io/common-name: $GRAFANA_HOST
    hosts: [$GRAFANA_HOSTS]
    tls:
      - secretName: grafana-tls
        hosts: [$GRAFANA_HOSTS]
VALUES
retry 24 kubectl -n monitoring wait certificate/grafana-tls --for=condition=Ready --timeout=10s

# -------------------------------------------------------------------- Done ---

step "Done"
kubectl get nodes -o wide
kubectl get pods -A
cat <<SUMMARY

Grafana:   https://$GRAFANA_HOST (user admin, self signed certificate)${GRAFANA_HOST6:+
IPv6:      https://$GRAFANA_HOST6}
Password:  kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
SUMMARY

newest_kernel=$(find /boot -name 'vmlinuz-*' | sort -V | tail -n 1)
if [ -f /run/reboot-required ] || [ "${newest_kernel#/boot/vmlinuz-}" != "$(uname -r)" ]; then
  echo "Rebooting in 1 minute to finish the system updates"
  shutdown -r +1
fi
