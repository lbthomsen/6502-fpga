#!/bin/sh
# Install verilator, nextpnr-ecp5 and Project Trellis into ./tools without
# root, from the Debian/Ubuntu archive (apt-get download + dpkg -x).
# The Makefile uses tools/ automatically when it exists.
#
# nextpnr and ecppack look for their databases under /usr/share, so their
# wrappers bind-mount tools/root/usr/share there in a private, unprivileged
# mount namespace (needs unshare and user namespaces).
#
# Runtime libraries (boost, python) must still come from the system.
set -e
cd "$(dirname "$0")/.."
mkdir -p tools/debs
cd tools/debs
apt-get download verilator nextpnr-ecp5 nextpnr-ecp5-chipdb fpga-trellis fpga-trellis-database
cd ..
for d in debs/*.deb; do dpkg -x "$d" root; done

cat > verilator <<'EOF'
#!/bin/sh
here=$(dirname "$(readlink -f "$0")")
VERILATOR_ROOT=$here/root/usr/share/verilator exec "$here/root/usr/bin/verilator" "$@"
EOF

for tool in nextpnr-ecp5 ecppack; do
cat > "$tool" <<EOF
#!/bin/sh
here=\$(dirname "\$(readlink -f "\$0")")
exec unshare -rm sh -c 'mount --bind "\$0/root/usr/share" /usr/share && exec "\$0/root/usr/bin/$tool" "\$@"' "\$here" "\$@"
EOF
done

chmod +x verilator nextpnr-ecp5 ecppack
./verilator --version
./nextpnr-ecp5 --version
