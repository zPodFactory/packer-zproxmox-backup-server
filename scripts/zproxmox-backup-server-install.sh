#!/bin/bash -eux

##
## Proxmox Backup Server
## Install Proxmox Backup Server
##

echo '> Installing Proxmox Backup Server...'

apt-get install -y proxmox-backup-server

echo '> Done'