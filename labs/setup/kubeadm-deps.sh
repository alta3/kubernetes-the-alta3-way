#!/bin/bash
set -euo pipefail

sudo apt update

sudo apt -y upgrade

sudo apt-get install -y apt-transport-https ca-certificates curl jq gnupg

sudo curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.31/deb/Release.key | sudo gpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg

echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.31/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list

sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
cat <<EOF | sudo tee /etc/apt/sources.list.d/containerd.list
deb [arch=amd64 signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu jammy stable
EOF
sudo apt update

sudo apt install -y containerd.io kubelet=1.31.4-1.1 kubeadm=1.31.4-1.1 kubectl=1.31.4-1.1

# -------------------------------------------------------------------------
# containerd config
# Previously this pulled the config from bchd with sshpass + password 'alta3',
# which fails on Ubuntu 26.04 (password SSH login is rejected). Instead, the
# caller pushes the file to /tmp/containerd_config.toml beforehand. If it is
# not there, generate a default config with SystemdCgroup enabled.
# -------------------------------------------------------------------------
sudo mkdir -p /etc/containerd
if [ -f /tmp/containerd_config.toml ]; then
  sudo cp /tmp/containerd_config.toml /etc/containerd/config.toml
else
  containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
  sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml
fi

cat <<EOF | sudo tee /etc/modules-load.d/containerd.conf
overlay
br_netfilter
kvm-intel
EOF

sudo modprobe overlay

sudo modprobe br_netfilter

cat <<EOF | sudo tee /etc/sysctl.d/99-kubernetes-cri.conf
net.bridge.bridge-nf-call-iptables  = 1
net.ipv4.ip_forward                 = 1
net.bridge.bridge-nf-call-ip6tables = 1
EOF

# -------------------------------------------------------------------------
# Ubuntu 26.04 FIX: keep systemd-networkd from turning IP forwarding off.
# Newer systemd-networkd (v256+) manages IPv4 forwarding itself and resets
# net.ipv4.ip_forward to 0 when it (re)configures interfaces, which undoes
# the sysctl setting above. Telling networkd to enable forwarding stops that.
# Only applied when systemd-networkd is actually running on this machine.
# -------------------------------------------------------------------------
if systemctl is-active --quiet systemd-networkd; then
  sudo mkdir -p /etc/systemd/networkd.conf.d
  cat <<EOF | sudo tee /etc/systemd/networkd.conf.d/10-kubernetes-forwarding.conf
[Network]
IPv4Forwarding=yes
IPv6Forwarding=yes
EOF
  sudo systemctl restart systemd-networkd
  # give networkd a moment to finish reconfiguring links
  sleep 3
fi

sudo sysctl --system

# Belt and braces: force it on now and confirm
sudo sysctl -w net.ipv4.ip_forward=1
if [ "$(cat /proc/sys/net/ipv4/ip_forward)" != "1" ]; then
  echo "ERROR: net.ipv4.ip_forward is still 0 on $(hostname)"
  exit 1
fi

sudo systemctl restart containerd

sudo systemctl enable containerd

sudo apt-mark hold kubelet kubeadm kubectl
