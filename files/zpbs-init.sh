#!/bin/zsh

# Path to the temporary OVF environment file
ZPBS_OVFENV_FILE="/tmp/ovfenv.xml"
# Path to the configuration file
ZPBS_CONFIG_FILE="/etc/zpbs.config"

# Parse command line arguments
EXTEND_DISK_MODE=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --extend-disk)
            EXTEND_DISK_MODE=true
            shift
            ;;
        *)
            echo "Unknown option: $1"
            echo "Usage: $0 [--extend-disk]"
            exit 1
            ;;
    esac
done


log() {
    local message="$1"                           # The message to log
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S') # Current timestamp

    echo "$message"
    # Append the timestamp and message to the CONFIG_FILE
    echo "[$timestamp] $message" >>$ZPBS_CONFIG_FILE
}


# Function to fetch OVF settings
appliance_config_ovf_settings() {
    log "Fetching OVF settings..."
    # Get OVF environment and save to file
    vmtoolsd --cmd 'info-get guestinfo.ovfEnv' >$ZPBS_OVFENV_FILE

    # Extract only the first PropertySection (direct child of Environment)
    # This is necessary when the VM is deployed inside a vApp, where the OVF
    # environment contains multiple PropertySection elements (one for each VM).
    # The first PropertySection belongs to the current VM.
    FIRST_PROP_SECTION=$(awk '/<PropertySection>/,/<\/PropertySection>/{print; if(/<\/PropertySection>/) exit}' $ZPBS_OVFENV_FILE)

    # Parse OVF properties from the extracted section
    OVF_HOSTNAME=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.hostname" oe:value="\([^"]*\).*/\1/p')
    OVF_DNS=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.dns" oe:value="\([^"]*\).*/\1/p')
    OVF_DOMAIN=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.domain" oe:value="\([^"]*\).*/\1/p')
    OVF_GATEWAY=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.gateway" oe:value="\([^"]*\).*/\1/p')
    OVF_IPADDRESS=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.ipaddress" oe:value="\([^"]*\).*/\1/p')
    OVF_NETPREFIX=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.netprefix" oe:value="\([^"]*\).*/\1/p')
    OVF_PASSWORD=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.password" oe:value="\([^"]*\).*/\1/p')
    OVF_SSHKEY=$(echo "$FIRST_PROP_SECTION" | sed -n 's/.*Property oe:key="guestinfo.sshkey" oe:value="\([^"]*\).*/\1/p')

    log "=========================================="
    log "ZPBS-INIT DEPLOYMENT DETECTED"
    log "=========================================="
    log "FQDN: $OVF_HOSTNAME.$OVF_DOMAIN"
    log "DNS: $OVF_DNS"
    log "Network: $OVF_IPADDRESS/$OVF_NETPREFIX"
    log "Gateway: $OVF_GATEWAY"
    log "SSH Key: $OVF_SSHKEY"
    log "=========================================="
}


# Function to configure the network
appliance_config_network() {
    log "Configuring network..."

    # Stop networking service first
    systemctl stop networking

    # Create /etc/network/interfaces file
    if [[ -n "$OVF_IPADDRESS" ]]; then
        # Static network configuration
        cat <<EOF >/etc/network/interfaces
# This file describes the network interfaces available on your system
# and how to activate them. For more information, see interfaces(5).

source /etc/network/interfaces.d/*

# The loopback network interface
auto lo
iface lo inet loopback

# The primary network interface
auto eth0
iface eth0 inet static
    address $OVF_IPADDRESS/$OVF_NETPREFIX
    gateway $OVF_GATEWAY
    dns-nameservers $OVF_DNS
EOF
    else
        # DHCP configuration
        cat <<EOF >/etc/network/interfaces
# This file describes the network interfaces available on your system
# and how to activate them. For more information, see interfaces(5).

source /etc/network/interfaces.d/*

# The loopback network interface
auto lo
iface lo inet loopback

# The primary network interface
auto eth0
iface eth0 inet dhcp
EOF
    fi

    # Start networking service
    systemctl start networking
    log "Networking configured and restarted."
}


# Function to configure the host
appliance_config_host() {
    log "Configuring hostname..."

    # Set the hostname
    hostnamectl set-hostname $OVF_HOSTNAME

    # Create /etc/hosts file for dnsmasq expand-hosts directive
    if [[ -n "$OVF_HOSTNAME" && -n "$OVF_IPADDRESS" && -n "$OVF_DOMAIN" ]]; then
        cat <<EOF >/etc/hosts
127.0.0.1       localhost
$OVF_IPADDRESS  $OVF_HOSTNAME.$OVF_DOMAIN    $OVF_HOSTNAME
EOF
        log "Hostname and /etc/hosts configured."
    else
        log "Warning: Missing hostname, IP address, or domain for /etc/hosts configuration."
    fi
}


# Function to configure storage
appliance_config_storage() {
    log "Configuring storage..."

    # Display disk usage before extending partitions
    log "Disk usage before extending partitions:"
    duf -only local

    # Rescan the disk (detect size change)
    echo 1 > /sys/class/block/sda/device/rescan

    # Grow partition 2 on /dev/sda
    if growpart /dev/sda 2; then
        log "Successfully extended partition 2 on /dev/sda."
    else
        log "Failed to extend partition 2 on /dev/sda. Exiting..."
        return 1
    fi

    # Grow partition 5 on /dev/sda
    if growpart /dev/sda 5; then
        log "Successfully extended partition 5 on /dev/sda."
    else
        log "Failed to extend partition 5 on /dev/sda. Exiting..."
        return 1
    fi

    # Resize the physical volume
    if pvresize /dev/sda5; then
        log "Successfully resized physical volume /dev/sda5."
    else
        log "Failed to resize physical volume /dev/sda5. Exiting..."
        return 1
    fi

    # Extend the logical volume to use all available free space
    if lvextend -l +100%FREE /dev/vg/root; then
        log "Successfully extended logical volume /dev/vg/root."
    else
        log "Failed to extend logical volume /dev/vg/root. Exiting..."
        return 1
    fi

    # Resize the filesystem
    if resize2fs /dev/vg/root; then
        log "Successfully resized filesystem on /dev/vg/root."
    else
        log "Failed to resize filesystem on /dev/vg/root. Exiting..."
        return 1
    fi

    # Display disk usage
    log "Disk usage after resizing:"
    duf -only local
}


# Function to configure credentials
appliance_config_credentials() {
    log "Configuring credentials..."

    # Update root password
    if [[ -n "$OVF_PASSWORD" ]]; then
        echo "root:$OVF_PASSWORD" | chpasswd
        log "Root password updated."
    else
        log "Warning: No password provided in OVF properties."
    fi

    # Add SSH key
    if [[ -n "$OVF_SSHKEY" ]]; then
        echo "$OVF_SSHKEY" >> /root/.ssh/authorized_keys
        log "SSH key added to authorized_keys."
    else
        log "Warning: No SSH key provided in OVF properties."
    fi
}


# Function to create and configure zadmin user
appliance_config_user() {
    local ZADMIN_USER="zadmin"

    log "Configuring user $ZADMIN_USER..."

    # Check if user already exists
    if id "$ZADMIN_USER" &>/dev/null; then
        log "User $ZADMIN_USER already exists, skipping creation."
        return 0
    fi

    # Create user with zsh shell (adduser will use /etc/skel for home directory)
    adduser --disabled-password --gecos "zProxmox Backup Server Admin" --shell /bin/zsh "$ZADMIN_USER"
    log "User $ZADMIN_USER created."

    # Add to sudo group
    usermod -aG sudo "$ZADMIN_USER"
    log "User $ZADMIN_USER added to sudo group."

    # Configure NOPASSWD sudo access
    echo "$ZADMIN_USER ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/$ZADMIN_USER
    chmod 440 /etc/sudoers.d/$ZADMIN_USER
    log "NOPASSWD sudo access configured for $ZADMIN_USER."

    # Set password (same as root)
    if [[ -n "$OVF_PASSWORD" ]]; then
        echo "$ZADMIN_USER:$OVF_PASSWORD" | chpasswd
        log "Password set for $ZADMIN_USER."
    else
        log "Warning: No password provided for $ZADMIN_USER."
    fi

    # Add SSH key (same as root)
    if [[ -n "$OVF_SSHKEY" ]]; then
        mkdir -p /home/$ZADMIN_USER/.ssh
        chmod 700 /home/$ZADMIN_USER/.ssh
        echo "$OVF_SSHKEY" >> /home/$ZADMIN_USER/.ssh/authorized_keys
        chmod 600 /home/$ZADMIN_USER/.ssh/authorized_keys
        chown -R $ZADMIN_USER:$ZADMIN_USER /home/$ZADMIN_USER/.ssh
        log "SSH key added for $ZADMIN_USER."
    else
        log "Warning: No SSH key provided for $ZADMIN_USER."
    fi
}


function appliance_config_proxmox_bs() {
    log "Configuring Proxmox Backup Server..."

    CN="$(hostname -f)"
    EMAIL="noreply@zpodfactory.io"
    C="US"
    ST="California"
    L="San Francisco"
    O="zPodFactory"
    OU="Proxmox Backup Server"

    # ---- hardcoded paths ----
    TMPDIR="/tmp/pbs-selfsigned"
    DEST="/etc/proxmox-backup"

    mkdir -p "$TMPDIR"
    chmod 700 "$TMPDIR"

    log "Generating Proxmox Backup Server self-signed cert for CN=$CN"
    # ---- generate key + self-signed cert (NO config file, use -subj + -addext) ----
    openssl req -x509 -nodes -newkey rsa:2048 -days 825 \
    -keyout "$TMPDIR/proxy.key" \
    -out "$TMPDIR/proxy.pem" \
    -subj "/C=$C/ST=$ST/L=$L/O=$O/OU=$OU/CN=$CN/emailAddress=$EMAIL" \
    -addext "subjectAltName=DNS:$CN" \
    -addext "keyUsage=keyEncipherment,digitalSignature" \
    -addext "extendedKeyUsage=serverAuth"

    cp "$TMPDIR/proxy.key" "$DEST/proxy.key"
    cp "$TMPDIR/proxy.pem" "$DEST/proxy.pem"

    chown root:backup   "$DEST/proxy.key" "$DEST/proxy.pem"
    chmod 640           "$DEST/proxy.key" "$DEST/proxy.pem"

    # Restart Proxmox Backup Server proxy service
    log "Restarting Proxmox Backup Server proxy service..."
    systemctl restart proxmox-backup-proxy

    # Clean up temporary files
    rm -rf "$TMPDIR"

    # For some reason after installing proxmox pkgs, the networking service is disabled
    systemctl enable networking

    log "Replaced Proxmox Backup Server self-signed cert for CN=$CN"

    # Disable Proxmox Backup Server Enterprise repository (not required for labs)
    echo 'Enabled: false' >> /etc/apt/sources.list.d/pbs-enterprise.sources

    # Disable Proxmox Backup Server nag script
    # Source: ProxmoxVE PBS Community script
    echo "DPkg::Post-Invoke { \"if [ -s /usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js ] && ! grep -q -F 'NoMoreNagging' /usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js; then sed -i '/data\\.status/{s/\\!//;s/active/NoMoreNagging/}' /usr/share/javascript/proxmox-widget-toolkit/proxmoxlib.js; fi\" };" >/etc/apt/apt.conf.d/no-nag-script

    # Reinstall Proxmox Backup Server widget toolkit to disable nag
    apt --reinstall install proxmox-widget-toolkit

    # Restart Proxmox Backup Server services
    systemctl restart proxmox-backup-proxy
    systemctl restart pmproxy
    systemctl restart proxmox-backup

    log "Proxmox Backup Server configured."
}


# Main execution logic
main() {
    if [[ "$EXTEND_DISK_MODE" == "true" ]]; then
        appliance_config_storage
        return
    fi

    # Check if the configuration file already exists
    if [[ -f "$ZPBS_CONFIG_FILE" ]]; then
        echo "$ZPBS_CONFIG_FILE exists. This script has already been executed. Exiting..."
        exit 0
    fi

    # Execute configuration functions
    appliance_config_ovf_settings
    appliance_config_network
    appliance_config_host
    appliance_config_storage
    appliance_config_credentials
    appliance_config_user
    appliance_config_proxmox_bs

    # Clean up temporary files
    if [[ -f "$ZPBS_OVFENV_FILE" ]]; then
        rm -vf "$ZPBS_OVFENV_FILE"
        log "Cleaned up temporary OVF environment file."
    fi

    echo "zProxmox Backup Server Setup complete"
}

# Invoke the main function
main
