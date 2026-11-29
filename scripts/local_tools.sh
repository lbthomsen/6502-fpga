#!/bin/sh
# Install verilator, nextpnr (ecp5 and ice40), Project Trellis, IceStorm and
# cc65 into ./tools without root, from the Debian/Ubuntu archive
# (apt-get download + dpkg -x). The Makefile uses tools/ automatically.
#
# nextpnr, ecppack, icepack and icetime look for their databases under
# /usr/share, so their wrappers bind-mount tools/root/usr/share there in a
# private, unprivileged mount namespace (needs unshare and user namespaces).
#
# Runtime libraries (boost, python) must still come from the system.
set -e
cd "$(dirname "$0")/.."
mkdir -p tools/debs
cd tools/debs
apt-get download verilator \
    nextpnr-ecp5 nextpnr-ecp5-chipdb fpga-trellis fpga-trellis-database \
    nextpnr-ice40 nextpnr-ice40-chipdb fpga-icestorm cc65
cd ..
for d in debs/*.deb; do dpkg -x "$d" root; done

cat > verilator <<'END'
#!/bin/sh
here=$(dirname "$(readlink -f "$0")")
VERILATOR_ROOT=$here/root/usr/share/verilator exec "$here/root/usr/bin/verilator" "$@"
END

# Tools that need /usr/share: run in a namespace with it bind-mounted.
for tool in nextpnr-ecp5 ecppack nextpnr-ice40 icepack icetime; do
    {
        echo '#!/bin/sh'
        echo 'here=$(dirname "$(readlink -f "$0")")'
        echo "exec unshare -rm sh -c 'mount --bind \"\$0/root/usr/share\" /usr/share && exec \"\$0/root/usr/bin/$tool\" \"\$@\"' \"\$here\" \"\$@\""
    } > "$tool"
done

# Tools that just need running.
for tool in ca65 ld65; do
    {
        echo '#!/bin/sh'
        echo 'here=$(dirname "$(readlink -f "$0")")'
        echo "exec \"\$here/root/usr/bin/$tool\" \"\$@\""
    } > "$tool"
done

chmod +x verilator nextpnr-ecp5 ecppack nextpnr-ice40 icepack icetime ca65 ld65
./verilator --version
./nextpnr-ecp5 --version
./nextpnr-ice40 --version
./ca65 --version
