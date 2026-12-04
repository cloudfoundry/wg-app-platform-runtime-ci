#!/bin/bash

THIS_FILE_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null 2>&1 && pwd )"
source "$THIS_FILE_DIR/../../shared/helpers/helpers.bash"
unset THIS_FILE_DIR

# Cross-compilation support.
# Set TARGET_ARCH (e.g. via the task's ENVS) to build every asset for an
# architecture other than the one the worker runs on. Only amd64 -> arm64 is
# supported; it needs gcc-aarch64-linux-gnu and libc6-dev-arm64-cross in the
# build image. When TARGET_ARCH is empty or equals the host arch, the build is
# native and none of the CROSS_* variables below are set.
# Called at the start of every build function: ENVS (TARGET_ARCH) are only
# exported after this file is sourced, so this cannot run at source time.
function setup_cross_env() {
    local HOST_ARCH
    CROSS_TRIPLE=""
    MUSL_ARCH=""
    KERNEL_INCLUDE="/usr/include"
    GO_CROSS_ENV=()
    case "$(uname -m)" in
        x86_64) HOST_ARCH=amd64 ;;
        aarch64|arm64) HOST_ARCH=arm64 ;;
        *) HOST_ARCH="$(uname -m)" ;;
    esac
    if [[ -n "${TARGET_ARCH:-}" && "${TARGET_ARCH}" != "${HOST_ARCH}" ]]; then
        if [[ "${HOST_ARCH}" != "amd64" || "${TARGET_ARCH}" != "arm64" ]]; then
            echo "Unsupported cross build ${HOST_ARCH} -> ${TARGET_ARCH}; only amd64 -> arm64 is supported" >&2
            exit 1
        fi
        CROSS_TRIPLE="aarch64-linux-gnu"
        MUSL_ARCH="aarch64"
        KERNEL_INCLUDE="/usr/${CROSS_TRIPLE}/include"
        GO_CROSS_ENV=("GOARCH=${TARGET_ARCH}" "CC=${CROSS_TRIPLE}-gcc")
    fi
    unset HOST_ARCH
}

# Fail early if the binary we just built is not for TARGET_ARCH.
function verify_elf_arch() {
    if [[ -z "${CROSS_TRIPLE}" ]]; then
        return 0
    fi
    local file_out
    file_out="$(file -L "$1")"
    if ! grep -q "ARM aarch64" <<< "${file_out}"; then
        echo "Expected an aarch64 binary, got: ${file_out}" >&2
        exit 1
    fi
}

function build_tar(){
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/tar"
    mkdir -p "${target}"

    local tmpDir=$(mktemp -d -p /tmp "build-tar-XXXX")

    rsync -aq "$source/" "$tmpDir"
    pushd "$tmpDir" || exit
    bosh sync-blobs
    ln -s ./blobs/tar ./tar
    ln -s ./blobs/musl ./musl
    echo "Executing tar packaging script"
    local packaging_log="$(mktemp -p /tmp "tar-packaging-XXXX.log")"
    if ! CROSS_TRIPLE="${CROSS_TRIPLE}" MUSL_ARCH="${MUSL_ARCH}" BOSH_INSTALL_TARGET="${target}" bash packages/tar/packaging &> "${packaging_log}"; then
        echo "tar packaging script failed:" >&2
        cat "${packaging_log}" >&2
        rm -f "${packaging_log}"
        exit 1
    fi
    rm -f "${packaging_log}"
    mv "${target}/tar" "${target}/run"
    verify_elf_arch "${target}/run"
    popd || exit
    rm -rf "$tmpDir"

    cat > "${target}/run.bash" << EOF
export TAR_BINARY="\$PWD/${built_dir}/tar/run"
EOF
}

function build_pkgconf(){
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    mkdir -p "${target}"
    local built_dir=$(basename "${target}")
    target="$target/pkgconf"
    mkdir -p "${target}/bin"

    # Use system pkgconf/pkg-config if available; avoids needing autotools in the CI image.
    local pkgconf_bin
    pkgconf_bin=$(which pkgconf 2>/dev/null || which pkg-config 2>/dev/null || true)
    if [[ -n "${pkgconf_bin}" ]]; then
        ln -sf "${pkgconf_bin}" "${target}/bin/pkgconf"
        ln -sf pkgconf "${target}/bin/pkg-config"
        return 0
    fi

    # Fall back: build from source (requires autoconf/automake/libtoolize).
    local tmpDir=$(mktemp -d -p /tmp "build-pkgconf-XXXX")
    rsync -aq "$source/" "$tmpDir"
    pushd "$tmpDir" || exit
    bosh sync-blobs
    ln -s ./blobs/pkgconf ./pkgconf
    # pkgconf's packaging script runs ./autogen.sh (the GitHub tag archive has no
    # pre-generated configure), which needs aclocal/autoconf/libtoolize. Real bosh
    # stemcells ship autotools system-wide; this CI image does not.
    apt-get update -qq && apt-get install -qq -y autoconf automake libtool
    echo "Executing pkg-config packaging script"
    local packaging_log="$(mktemp -p /tmp "pkg-config-packaging-XXXX.log")"
    if ! BOSH_INSTALL_TARGET="${target}" bash packages/pkgconf/packaging &> "${packaging_log}"; then
        echo "pkg-config packaging script failed:" >&2
        cat "${packaging_log}" >&2
        rm -f "${packaging_log}"
        exit 1
    fi
    rm -f "${packaging_log}"
    popd || exit
    rm -rf "$tmpDir"
}

function build_musl(){
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/musl"
    mkdir -p "${target}"

    local tmpDir=$(mktemp -d -p /tmp "build-musl-XXXX")

    rsync -aq "$source/" "$tmpDir"
    pushd "$tmpDir" || exit
    bosh sync-blobs
    local musl_tarball="$(ls ./blobs/musl/musl-*.tar.gz)"
    tar xzf "$musl_tarball" --strip-components=1
    echo "Building musl gcc..."
    local configure_args=()
    if [[ -n "${CROSS_TRIPLE}" ]]; then
        configure_args+=("--target=${MUSL_ARCH}" "CROSS_COMPILE=${CROSS_TRIPLE}-")
    fi
    ./configure --prefix="$target" ${configure_args[@]+"${configure_args[@]}"} &> /dev/null
    make install &> /dev/null

    # musl ships no kernel headers; borrow the ones for the target arch.
    # (Natively, /usr/include/asm-generic doubles as asm/, as before.)
    ln -sf "${KERNEL_INCLUDE}/linux" "$target/include/"
    ln -sf "${KERNEL_INCLUDE}/asm-generic" "$target/include/"
    if [[ -n "${CROSS_TRIPLE}" ]]; then
        ln -sf "${KERNEL_INCLUDE}/asm" "$target/include/"
    else
        ln -sf /usr/include/asm-generic "$target/include/asm"
    fi

    popd || exit
    rm -rf "$tmpDir"

    cat > "${target}/run.bash" << EOF
export MUSL_BINARY="\$PWD/${built_dir}/musl/bin/musl-gcc"
EOF
}

function build_iptables(){
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    build_pkgconf $source "/var/vcap/packages"

    local built_dir=$(basename "${target}")
    target="$target/iptables"
    mkdir -p "${target}"

    local tmpDir=$(mktemp -d -p /tmp "build-iptables-XXXX")

    rsync -aq "$source/" "$tmpDir"
    pushd "$tmpDir" || exit
    bosh sync-blobs
    ln -s ./blobs/iptables ./iptables
    echo "Executing iptables packaging script"
    local packaging_log="$(mktemp -p /tmp "iptables-packaging-XXXX.log")"
    if ! STATIC=true CROSS_TRIPLE="${CROSS_TRIPLE}" BOSH_INSTALL_TARGET="/var/vcap/packages/iptables" bash packages/iptables/packaging &> "${packaging_log}"; then
        echo "iptables packaging script failed:" >&2
        cat "${packaging_log}" >&2
        rm -f "${packaging_log}"
        exit 1
    fi
    rm -f "${packaging_log}"
    cp -aL "/var/vcap/packages/iptables/sbin/iptables" "${target}/iptables"
    cp -aL "/var/vcap/packages/iptables/sbin/iptables-restore" "${target}/iptables-restore"
    verify_elf_arch "${target}/iptables"
    verify_elf_arch "${target}/iptables-restore"
    popd || exit
    rm -rf "$tmpDir"

    cat > "${target}/run.bash" << EOF
export IPTABLES_BINARY="\$PWD/${built_dir}/iptables/iptables"
export IPTABLES_RESTORE_BINARY="\$PWD/${built_dir}/iptables/iptables-restore"
EOF
}

function build_nstar(){
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    if [[ "${WITH_MUSL:-no}" != "no" ]]; then
        build_musl "$(echo ${source}|cut -d '/' -f1)" "${target}"
        . "${target}/musl/run.bash"
    fi

    local built_dir=$(basename "${target}")
    target="$target/nstar"
    mkdir -p "${target}"

    pushd "$source" || exit
    make clean
    if [  "${WITH_MUSL:-no}" != "no" ]; then
        REALGCC="${CROSS_TRIPLE:+${CROSS_TRIPLE}-}gcc" CC="${MUSL_BINARY}" make
    else
        CC="${CROSS_TRIPLE:+${CROSS_TRIPLE}-}gcc" make
    fi
    verify_elf_arch nstar
    mv nstar "${target}"
    popd || exit

    cat > "${target}/run.bash" << EOF
export NSTAR_BINARY="\$PWD/${built_dir}/nstar/nstar"
EOF

}

function build_socket2me(){
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/socket2me"
    mkdir -p "${target}"

    pushd "$source" || exit
    go build -o "${target}/run" ./cmd/socket2me
    popd || exit

    cat > "${target}/run.bash" << EOF
export SOCKET2ME_BINARY="\$PWD/${built_dir}/socket2me/run"
EOF

}

function build_fake_runc_stderr(){
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/fake_runc_stderr"
    mkdir -p "${target}"

    pushd "$source" || exit
    go build -mod=mod -o "${target}/run" code.cloudfoundry.org/guardian/gqt/cmd/fake_runc_stderr
    popd || exit

    cat > "${target}/run.bash" << EOF
export FAKE_RUNC_STDERR_BINARY="\$PWD/${built_dir}/fake_runc_stderr/run"
EOF

}

function build_runc() {
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/runc"
    mkdir -p "${target}"

    local pkg_config_path="${PKG_CONFIG_PATH:-}"
    local libseccomp_tmp=""
    if [[ -n "${CROSS_TRIPLE}" ]]; then
        # The image's libseccomp-dev is for the build arch; build a static
        # libseccomp for the target arch from the release blob instead.
        libseccomp_tmp=$(mktemp -d -p /tmp "build-libseccomp-XXXX")
        local libseccomp_prefix="${libseccomp_tmp}/prefix"
        local release_root
        release_root="$(cd "$source/../../.." && pwd)"
        pushd "${release_root}" || exit
        bosh sync-blobs
        popd || exit
        tar xzf "${release_root}"/blobs/libseccomp/libseccomp-*.tar.gz -C "${libseccomp_tmp}"
        pushd "${libseccomp_tmp}"/libseccomp-* || exit
        ./configure --prefix="${libseccomp_prefix}" --host="${CROSS_TRIPLE}" --build="$(gcc -dumpmachine)" \
            --enable-static --disable-shared &> /dev/null
        make install &> /dev/null
        popd || exit
        pkg_config_path="${libseccomp_prefix}/lib/pkgconfig"
    fi

    pushd "$source" || exit
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} PKG_CONFIG_PATH="${pkg_config_path}" CGO_ENABLED=1 go build \
        -trimpath \
        -buildmode=pie \
        -tags "seccomp urfave_cli_no_docs netgo osusergo" \
        -ldflags "-X main.gitCommit= -linkmode external -extldflags -static-pie" \
        -o "${target}/runc" \
        github.com/opencontainers/runc
    popd || exit
    if [[ -n "${libseccomp_tmp}" ]]; then
        rm -rf "${libseccomp_tmp}"
    fi
    verify_elf_arch "${target}/runc"

    cat > "${target}/run.bash" << EOF
export RUNC_BINARY="\$PWD/${built_dir}/runc/runc"
EOF
}

function build_grootfs() {
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/grootfs"
    mkdir -p "${target}"

    pushd "$source" || exit
    # cgo is required (XFS quota support), so cross builds need the cross gcc.
    # Link statically (and avoid cgo user/DNS lookups) so the binaries embedded
    # in the standalone gdn don't depend on the host's libc.
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} CGO_ENABLED=1 go build -tags "cloudfoundry osusergo netgo" -ldflags "-linkmode external -extldflags=-static" -o "${target}/grootfs" ./grootfs
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} CGO_ENABLED=1 go build -tags "cloudfoundry osusergo netgo" -ldflags "-linkmode external -extldflags=-static" -o "${target}/tardis" ./grootfs/store/filesystems/overlayxfs/tardis
    verify_elf_arch "${target}/grootfs"
    verify_elf_arch "${target}/tardis"
    chmod u+s "${target}/tardis"
    popd || exit

    cat <<EOF > ${target}/grootfs-privileged.yml
---
store: /var/lib/grootfs/store-privileged
tardis_bin: \${GROOTFS_TARDIS_BINARY}
newuidmap_bin: \${IDMAPPER_NEWUIDMAP_BINARY}
newgidmap_bin: \${IDMAPPER_NEWGIDMAP_BINARY}
log_level: error

create:
  with_clean: false
  without_mount: false

init:
  store_size_bytes: 51398832128
EOF

cat <<EOF > ${target}/grootfs.yml
---
store: /var/lib/grootfs/store
tardis_bin: \${GROOTFS_TARDIS_BINARY}
newuidmap_bin: \${IDMAPPER_NEWUIDMAP_BINARY}
newgidmap_bin: \${IDMAPPER_NEWGIDMAP_BINARY}
log_level: error

create:
  with_clean: false
  without_mount: false

init:
  store_size_bytes: 51398832128
EOF

cat > "${target}/run.bash" << EOF
export GROOTFS_BINARY="\$PWD/${built_dir}/grootfs/grootfs"
export GROOTFS_TARDIS_BINARY="\$PWD/${built_dir}/grootfs/tardis"
export GROOTFS_REGULAR_CONFIG="\$PWD/${built_dir}/grootfs/grootfs.yml"
export GROOTFS_PRIVILEGED_CONFIG="\$PWD/${built_dir}/grootfs/grootfs-privileged.yml"
EOF
}

function build_init() {
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    if [[ "${WITH_MUSL:-no}" != "no" ]]; then
        build_musl "$(echo ${source}|cut -d '/' -f1)" "${target}"
        . "${target}/musl/run.bash"
    fi

    local built_dir=$(basename "${target}")
    target="$target/init"
    mkdir -p "${target}"

    pushd "$source" || exit
    if [  "${WITH_MUSL:-no}" != "no" ]; then
        REALGCC="${CROSS_TRIPLE:+${CROSS_TRIPLE}-}gcc" "${MUSL_BINARY}" -static -o init init.c ignore_sigchild.c
    else
        "${CROSS_TRIPLE:+${CROSS_TRIPLE}-}gcc" -static -o init init.c ignore_sigchild.c
    fi
    verify_elf_arch init
    mv init "${target}/init"
    popd || exit

    cat > "${target}/run.bash" << EOF
export INIT_BINARY="\$PWD/${built_dir}/init/init"
EOF
}

function build_gdn() {
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/gdn"
    mkdir -p "${target}"

    verify_go

    pushd "$source" || exit
    go build -tags daemon -o "${target}/gdn" ./cmd/gdn
    popd || exit

    cat > "${target}/run.bash" << EOF
export GDN_BINARY="\$PWD/${built_dir}/gdn/gdn"
EOF
}

function build_dadoo() {
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/dadoo"
    mkdir -p "${target}"

    verify_go

    pushd "$source" || exit
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} CGO_ENABLED=0 go build -o "${target}/dadoo" ./cmd/dadoo
    verify_elf_arch "${target}/dadoo"
    popd || exit

    cat > "${target}/run.bash" << EOF
export DADOO_BINARY="\$PWD/${built_dir}/dadoo/dadoo"
EOF
}

function build_idmapper() {
    setup_cross_env
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/idmapper"
    mkdir -p "${target}"

    verify_go

    pushd "$source" || exit
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} CGO_ENABLED=0 go build -o "${target}/newuidmap" ./idmapper/cmd/newuidmap
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} CGO_ENABLED=0 go build -o "${target}/newgidmap" ./idmapper/cmd/newgidmap
    env ${GO_CROSS_ENV[@]+"${GO_CROSS_ENV[@]}"} CGO_ENABLED=0 go build -o "${target}/maximus" ./idmapper/cmd/maximus
    verify_elf_arch "${target}/newuidmap"
    verify_elf_arch "${target}/newgidmap"
    verify_elf_arch "${target}/maximus"
    popd || exit

    cat > "${target}/run.bash" << EOF
export IDMAPPER_NEWUIDMAP_BINARY="\$PWD/${built_dir}/idmapper/newuidmap"
export IDMAPPER_NEWGIDMAP_BINARY="\$PWD/${built_dir}/idmapper/newgidmap"
export IDMAPPER_MAXIMUS_BINARY="\$PWD/${built_dir}/idmapper/maximus"
EOF
}

function build_containerd() {
    local source="${1?Provide source dir}"
    local target="${2?Provide target dir}"

    local built_dir=$(basename "${target}")
    target="$target/containerd"
    mkdir -p "${target}"

    local tmpDir=$(mktemp -d -p /tmp "build-containerd-XXXX")

    rsync -aq "$source/" "$tmpDir"
    pushd "$source" || exit
    bosh sync-blobs
    local containerd_tarball="$(ls ./blobs/containerd/containerd-*.tar.gz)"
    tar xzf "$containerd_tarball" --strip-components=1
    mv -f ctr "${target}/ctr"
    mv -f containerd "${target}/containerd"
    mv -f containerd-shim-runc-v2 "${target}/containerd-shim-runc-v2"

    popd || exit
    rm -rf "$tmpDir"

    cat > "${target}/run.bash" << EOF
export CONTAINERD_BINARY="\$PWD/${built_dir}/containerd/containerd"
export CONTAINERD_SHIM_RUNC_V2_BINARY="\$PWD/${built_dir}/containerd/containerd-shim-runc-v2"
export CONTAINERD_CTR_BINARY="\$PWD/${built_dir}/containerd/ctr"
EOF
}
