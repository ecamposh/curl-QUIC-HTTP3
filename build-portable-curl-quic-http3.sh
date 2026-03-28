# Instructions
# Install docker container runtime engine https://docs.docker.com/engine/install/
# copy/paste the whole docker script into bash and execute it
# this will leave a curl-h3-portable.tar.gz under the current path
# tar -xzvf curl-h3-portable.tar.gz
# ./run-curl --version
# ./run-curl --cacert "certs/ca-certificates.crt" --http3 -I https://www.google.com

docker run --rm -v "$(pwd):/out" debian:11 bash -c '
set -e

export DEBIAN_FRONTEND=noninteractive
export PREFIX=/opt/h3
export SRC=/usr/local/src

OPENSSL_VERSION=3.5.1
NGHTTP3_VERSION=v1.11.0
NGTCP2_VERSION=v1.15.1
CURL_VERSION=curl-8_17_0

# === 1. UPDATE AND INSTALL BUILD TOOLS ===
apt-get update && \
apt-get install -y \
    ca-certificates \
    build-essential \
    autoconf \
    automake \
    libtool \
    pkg-config \
    git \
    cmake \
    perl \
    zlib1g-dev \
    file \
    binutils && \
rm -rf /var/lib/apt/lists/*

mkdir -p "$SRC"
cd "$SRC"

# === 2. BUILD OpenSSL (QUIC-capable) ===
git clone --depth 1 -b openssl-${OPENSSL_VERSION} https://github.com/openssl/openssl.git
cd openssl
./config --prefix=${PREFIX}/openssl --libdir=lib
make -j"$(nproc)"
make install_sw

# === 3. BUILD nghttp3 ===
cd "$SRC"
git clone --depth 1 -b ${NGHTTP3_VERSION} https://github.com/ngtcp2/nghttp3.git
cd nghttp3
git submodule update --init
autoreconf -fi
./configure --prefix=${PREFIX}/nghttp3 --enable-lib-only
make -j"$(nproc)"
make install

# === 4. BUILD ngtcp2 AGAINST OpenSSL + nghttp3 ===
cd "$SRC"
git clone --depth 1 -b ${NGTCP2_VERSION} https://github.com/ngtcp2/ngtcp2.git
cd ngtcp2
autoreconf -fi
export PKG_CONFIG_PATH=${PREFIX}/openssl/lib/pkgconfig:${PREFIX}/nghttp3/lib/pkgconfig
LDFLAGS="-Wl,-rpath,${PREFIX}/openssl/lib" \
./configure \
    --prefix=${PREFIX}/ngtcp2 \
    --enable-lib-only \
    --with-openssl
make -j"$(nproc)"
make install

# === 5. BUILD curl WITH HTTP/3 ===
cd "$SRC"
git clone --depth 1 -b ${CURL_VERSION} https://github.com/curl/curl.git
cd curl
autoreconf -fi
export PKG_CONFIG_PATH=${PREFIX}/openssl/lib/pkgconfig:${PREFIX}/ngtcp2/lib/pkgconfig:${PREFIX}/nghttp3/lib/pkgconfig
LDFLAGS="-Wl,-rpath,${PREFIX}/openssl/lib" \
./configure \
    --prefix=${PREFIX}/curl \
    --with-openssl=${PREFIX}/openssl \
    --with-ngtcp2=${PREFIX}/ngtcp2 \
    --with-nghttp3=${PREFIX}/nghttp3 \
    --disable-static \
    --enable-shared \
    --without-libpsl
make -j"$(nproc)"
make install

# === 6. LOCATE curl ===
CURL_PATH=${PREFIX}/curl/bin/curl
echo "Found curl at: $CURL_PATH"

# === 7. CREATE BUNDLE (NO GLIBC CORES) ===
mkdir -p /portable/bin /portable/lib /portable/certs
cp "$CURL_PATH" /portable/bin/curl
strip /portable/bin/curl || true

# Copy direct runtime deps, excluding glibc core pieces
ldd "$CURL_PATH" | grep "=>" | awk "{print \$3}" | while read lib; do
    case "$lib" in
        "" ) ;;
        */libc.so.*|*/libpthread.so.*|*/ld-linux-*.so.*|*/libm.so.*|*/librt.so.*|*/libdl.so.*|*/libutil.so.*|*/libgcc_s.so.*)
            echo "Skipping glibc core: $lib" ;;
        *)
            [ -f "$lib" ] && cp -v -n "$lib" /portable/lib/ || true ;;
    esac
done

# Explicitly copy the HTTP/3 stack we built
find ${PREFIX}/openssl/lib -maxdepth 1 -type f -name "libssl.so*" -exec cp -v -n {} /portable/lib/ \;
find ${PREFIX}/openssl/lib -maxdepth 1 -type f -name "libcrypto.so*" -exec cp -v -n {} /portable/lib/ \;
find ${PREFIX}/ngtcp2/lib  -maxdepth 1 -type f -name "libngtcp2*.so*" -exec cp -v -n {} /portable/lib/ \;
find ${PREFIX}/nghttp3/lib -maxdepth 1 -type f -name "libnghttp3*.so*" -exec cp -v -n {} /portable/lib/ \;
find ${PREFIX}/curl/lib    -maxdepth 1 -type f -name "libcurl.so*"    -exec cp -v -n {} /portable/lib/ \;

# CA certs
cp -a /etc/ssl/certs/. /portable/certs/

# === 8. WRAPPER SCRIPT ===
cat > /portable/run-curl <<\EOF
#!/bin/bash
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LD_LIBRARY_PATH="$DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export SSL_CERT_DIR="$DIR/certs"
exec "$DIR/bin/curl" "$@"
EOF
chmod +x /portable/run-curl

# === 9. TEST BUNDLE ===
/portable/run-curl --version
/portable/run-curl --version | grep -i HTTP3
echo "SUCCESS: curl HTTP/3 bundle is ready"

# === 10. CREATE TARBALL ===
cd /portable
tar czf /out/curl-h3-portable.tar.gz .
echo "SUCCESS: curl-h3-portable.tar.gz created"
'
