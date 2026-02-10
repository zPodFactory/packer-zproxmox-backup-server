#!/bin/bash -eux

##
## zProxmox Backup Server ZFS
## Install ZFS packages and build zfs module
##

echo '> Installing ZFS...'

# Add contrib to /etc/apt/sources.list for zfs packages
sed -Ei '
/^[[:space:]]*#/b;
/^[[:space:]]*(deb|deb-src)[[:space:]]/ {
  /[[:space:]]contrib([[:space:]]|$)/b
  s/[[:space:]]main([[:space:]]|$)/ main contrib\1/
}
' /etc/apt/sources.list

# Update package list
apt-get update

# Install zfs packages
apt-get install -y dkms build-essential linux-headers-$(uname -r) zfs-dkms zfsutils-linux

# Install zfs modules
#dkms autoinstall -k "$(uname -r)"

# Enable zfs services
systemctl enable zfs-import-cache
systemctl enable zfs-mount
systemctl enable zfs.target

echo '> Done'