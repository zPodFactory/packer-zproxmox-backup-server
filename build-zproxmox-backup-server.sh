#!/bin/sh

rm -rf output-zproxmox-backup-server-*

packer build \
    --var-file="zproxmox-backup-server-builder.json" \
    --var-file="zproxmox-backup-server-4.1.2.json" \
    zproxmox-backup-server.json
