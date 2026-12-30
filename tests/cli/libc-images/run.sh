#!/usr/bin/env bash
# Run as an unprivileged user on x86-64 Linux. See README.md.
set -euo pipefail
test "$(id -u)" -ne 0
test "$(uname -m)" = x86_64
scratch=$(mktemp -d /tmp/luma-libc-smoke.XXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
echo "Using temporary image files in $scratch"
cp "$1" "$scratch/luma"
compilers=(luma)
if [ "$#" -ge 2 ]; then
    cp "$2" "$scratch/release-luma"
    chmod u+x "$scratch/release-luma"
    compilers+=(release-luma)
fi
cp "$(dirname "$0")/smoke.sh" "$scratch"
cd "$scratch"
sha256sum "${compilers[@]}" | tee compiler.sha256
mkdir -m700 home runtime tmp
export HOME="$PWD/home" XDG_RUNTIME_DIR="$PWD/runtime" TMPDIR="$PWD/tmp"
local_podman() {
    podman --root "$PWD/graph" --runroot "$PWD/run" --storage-driver vfs \
        --tmpdir "$PWD/tmp/podman" --events-backend file "$@"
}
inside() {
    bwrap --die-with-parent --bind "$PWD/$d" / --proc /proc --dev /dev --unshare-pid \
        --unshare-ipc --unshare-uts --clearenv --setenv PATH /usr/sbin:/usr/bin:/sbin:/bin \
        --setenv LUMA_TEST_IMAGE "$d" --setenv HOME /tmp --setenv LC_ALL C --chdir /tmp -- /bin/sh -eu -c "$1"
}
for d in debian alpine; do
    # Official Debian trixie-slim and Alpine 3.23 releases.
    case "$d" in
        debian) digest=faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 ;;
        alpine) digest=469c9ea410b9215eaee7976ba6c0639039b444be8e5d638f7abbada189971eb2 ;;
    esac
    image="docker.io/library/$d@sha256:$digest"
    local_podman pull "$image"
    id=$(local_podman create --user 1000:1000 --cap-drop all "$image" sh)
    mkdir "$d"
    local_podman export "$id" | tar --no-same-owner -xf - -C "$d"
    local_podman rm "$id"
    local_podman rmi "$image"
    cp --remove-destination /etc/resolv.conf "$d/etc/resolv.conf"
    cp "${compilers[@]}" smoke.sh "$d/tmp/"
    inside 'sh smoke.sh bare' 2>&1 | tee "$d-bare.log"
    if [ "$d" = debian ]; then
        inside 'apt-get update
            apt-get --download-only -y --no-install-recommends install gcc libc6-dev binutils musl-tools
            for f in /var/cache/apt/archives/*.deb; do dpkg-deb -x "$f" /; done' >"$d-install.log" 2>&1 || { tail -40 "$d-install.log"; exit 1; }
    else
        inside 'apk --no-cache --no-scripts --no-chown add gcc musl-dev binutils' >"$d-install.log" 2>&1 || { tail -40 "$d-install.log"; exit 1; }
        cp debian/tmp/glibc-only.o alpine/tmp/
    fi
    inside 'sh smoke.sh' 2>&1 | tee "$d-test.log"
done
