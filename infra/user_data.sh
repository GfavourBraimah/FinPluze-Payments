#!/bin/bash
# Runs once, as root, on first boot. Log: /var/log/cloud-init-output.log
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive

# The server has no internet access until Terraform attaches the Elastic IP
until curl -fsS --max-time 5 -o /dev/null https://checkip.amazonaws.com; do sleep 5; done

# 2 GB of swap so Docker builds don't exhaust a 1 GB server
fallocate -l 2G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab

apt-get update
apt-get install -y docker.io docker-buildx nginx certbot python3-certbot-nginx cron curl
snap wait system seed.loaded
snap install aws-cli --classic

systemctl enable --now docker nginx cron
usermod -aG docker ubuntu

install -d -o ubuntu -g ubuntu /home/ubuntu/finpulze
