#!/bin/bash
# Runs once, on first boot. setup.sh fills in the server number.
dnf install -y nginx
echo "<h1>Server __N__</h1>" > /usr/share/nginx/html/index.html
echo "ok" > /usr/share/nginx/html/health.html
systemctl enable --now nginx
