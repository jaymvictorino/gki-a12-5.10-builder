#!/bin/bash
# Android 12-5.10 Kernel Build Script
set -euo pipefail

# --- Toolchain -------------------------------------------------------------
# AOSP Clang 12.0.5 (r416183b) - Required for GKI KMI compatibility
readonly CLANG_VERSION="r416183b"
readonly TOOLCHAIN_ROOT="$HOME/kernel/toolchain"
readonly CLANG_HOME="$TOOLCHAIN_ROOT/clang-12"
readonly CLANG_URL="https://android.googlesource.com/platform//prebuilts/clang/host/linux-x86/+archive/b669748458572622ed716407611633c5415da25c/clang-${CLANG_VERSION}.tar.gz"
readonly OUT_DIR="out"
readonly TARGET_ARCH="arm64"
readonly TIMEZONE="Asia/Manila"
rc=0  # Di-set oleh EXIT trap saat failure, dibaca dari trap itu juga.

# --- Build Type (normal or staging) ---------------------------------------------------------------
readonly BUILD_TYPE="${BUILD_TYPE:-normal}"
if [[ "$BUILD_TYPE" == "staging" ]]; then
    readonly LOCAL_VERSION="-hwhe-idk"
else
    readonly LOCAL_VERSION="-hwhe-ic"
fi

# --- Logging ---------------------------------------------------------------
log_info() { printf '\033[0;32m[INFO]\033[0m %s\n' "$1"; }
log_warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$1"; }
log_err()  { printf '\033[0;31m[ERROR]\033[0m %s\n' "$1" >&2; }

# --- Toolchain Fetcher -----------------------------------------------------
# Args: name url dest marker
fetch_toolchain() {
    local n=$1 u=$2 d=$3 m=$4
    [[ -n "$m" && -e "$d/$m" ]] && { log_info "Toolchain $n sudah siap."; return 0; }
    log_info "Mengunduh toolchain $n..."
    mkdir -p "$d"
    local t; t=$(mktemp) || { log_err "Gagal mktemp."; return 1; }
    
    local -a cmd
    if   command -v curl >/dev/null; then cmd=(curl -fL "$u" -o "$t")
    elif command -v wget >/dev/null; then cmd=(wget -qO "$t" "$u")
    else rm -f "$t"; log_err "curl atau wget tidak ditemukan."; return 1; fi
    
    if ! "${cmd[@]}"; then
        rm -f "$t"; log_err "Gagal mengunduh $u."; return 1
    fi
    
    log_info "Mengekstrak..."
    # Auto-detect compression format (xz, gzip, or bzip2)
    local tar_flag="-xJf"
    if file "$t" | grep -q "gzip compressed"; then
        tar_flag="-xzf"
    elif file "$t" | grep -q "bzip2 compressed"; then
        tar_flag="-xjf"
    fi
    
    if ! tar "$tar_flag" "$t" -C "$d"; then
        rm -f "$t"; log_err "Gagal mengekstrak."; return 1
    fi
    rm -f "$t"
    [[ -e "$d/$m" ]] || { log_err "Toolchain $n tidak berisi $m."; return 1; }
}

# --- Kernel Build Steps ----------------------------------------------------
setup_environment() {
    export PATH="$CLANG_HOME/bin:$PATH" LLVM=1 LLVM_IAS=1 \
           ARCH="$TARGET_ARCH" LOCALVERSION="$LOCAL_VERSION" LTO=thin \
           TZ="$TIMEZONE"
}

setup_nomount() {
    log_info "Mengintegrasikan NoMount ke dalam kernel..."
    curl -fsSL https://raw.githubusercontent.com/maxsteeel/nomount/refs/heads/dev/kernel/setup.sh | bash -
}

configure_kernel() {
    log_info "Menyiapkan konfigurasi kernel..."
    mkdir -p "$OUT_DIR"
    printf '%s' "-g$(git rev-parse --short HEAD 2>/dev/null || true)" > .scmversion
    make O="$OUT_DIR" gki_defconfig
    scripts/config --file "$OUT_DIR/.config" \
        -e LTO_CLANG -e LTO_CLANG_THIN -d LTO_NONE -d LTO_CLANG_FULL \
        -e NOMOUNT
        
    make O="$OUT_DIR" olddefconfig savedefconfig
}

build_kernel() {
    log_info "Memulai kompilasi kernel (Image)..."
    make -j"$(nproc --all)" O="$OUT_DIR" Image
}

print_kernel_version() {
    local f=$OUT_DIR/include/generated/utsrelease.h
    [[ -f "$f" ]] || { log_warn "utsrelease.h tidak ditemukan."; return; }
    local v
    v=$(awk -F'"' '/^#define[[:space:]]+UTS_RELEASE[[:space:]]+/{print $2; exit}' "$f")
    [[ -n "$v" ]] && log_info "Versi Kernel target: $v"
}

verify_kmi() {
    log_info "Menjalankan verifikasi KMI..."
    [[ -f KMI_function_symbols_test.py ]] || {
        log_warn "KMI_function_symbols_test.py tidak ditemukan. Verifikasi dilewati."
        return
    }
    python3 KMI_function_symbols_test.py android/abi_gki_aarch64.xml "$OUT_DIR/vmlinux.symvers"
}

# --- Main ------------------------------------------------------------------
main() {
    local t0=$SECONDS
    trap 'rc=$?; if (( rc )); then log_err "Build gagal (exit=$rc) setelah $((SECONDS/60))m $((SECONDS%60))s"; fi' EXIT

    fetch_toolchain "clang-12" "$CLANG_URL" "$CLANG_HOME" bin/clang
    setup_environment
    setup_nomount
    configure_kernel
    build_kernel

    log_info "Kompilasi selesai dalam $(((SECONDS-t0)/60))m $(((SECONDS-t0)%60))s"
    print_kernel_version
    verify_kmi

    trap - EXIT
    log_info "Proses build secara keseluruhan selesai dengan sukses!"
}

main "$@"
