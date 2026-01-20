# syntax=docker/dockerfile:1

FROM ubuntu:20.04 AS zano-build

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        libbz2-dev \
        libicu-dev \
        libz-dev \
        zlib1g-dev \
        libzmq3-dev \
        bzip2 \
        autotools-dev \
    && rm -rf /var/lib/apt/lists/*

# Lib Settings
ARG CMAKE_VERSION_DOT=3.26.3
ARG CMAKE_HASH=8ec0ef24375a1d0e78de2f790b4545d0718acc55fd7e2322ecb8e135696c77fe

ARG BOOST_VERSION=1_84_0
ARG BOOST_VERSION_DOT=1.84.0
ARG BOOST_HASH=cc4b893acf645c9d4b698e9a0f08ca8846aa5d6c68275c14c3e7949c24109454

ARG OPENSSL_VERSION_DOT=1.1.1w
ARG OPENSSL_HASH=cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8
ARG MAKE_JOBS=1
ARG NODE_VERSION=14.21.3
ARG NODE_SHA256=05c08a107c50572ab39ce9e8663a2a2d696b5d262d5bd6f98d84b997ce932d9a

ENV BOOST_ROOT=/opt/boost
ENV OPENSSL_ROOT_DIR=/opt/openssl

# Install CMake
RUN set -eux; \
    curl -L -o cmake-${CMAKE_VERSION_DOT}-Linux-x86_64.sh \
        https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION_DOT}/cmake-${CMAKE_VERSION_DOT}-Linux-x86_64.sh; \
    echo "${CMAKE_HASH}  cmake-${CMAKE_VERSION_DOT}-Linux-x86_64.sh" | sha256sum -c; \
    mkdir -p /opt/cmake; \
    sh cmake-${CMAKE_VERSION_DOT}-Linux-x86_64.sh --prefix=/opt/cmake --skip-license; \
    ln -s /opt/cmake/bin/cmake /usr/local/bin/cmake; \
    cmake --version; \
    rm cmake-${CMAKE_VERSION_DOT}-Linux-x86_64.sh

# Build Boost
RUN set -eux; \
    curl -L -o boost_${BOOST_VERSION}.tar.bz2 \
        https://downloads.sourceforge.net/project/boost/boost/${BOOST_VERSION_DOT}/boost_${BOOST_VERSION}.tar.bz2; \
    echo "${BOOST_HASH}  boost_${BOOST_VERSION}.tar.bz2" | sha256sum -c; \
    tar -xvf boost_${BOOST_VERSION}.tar.bz2; \
    cd boost_${BOOST_VERSION}; \
    ./bootstrap.sh --with-libraries=system,filesystem,thread,date_time,chrono,regex,serialization,atomic,program_options,locale,timer,log,iostreams; \
    ./b2 install --prefix=${BOOST_ROOT}

# Build OpenSSL
RUN set -eux; \
    curl -L -o openssl-${OPENSSL_VERSION_DOT}.tar.gz \
        https://www.openssl.org/source/openssl-${OPENSSL_VERSION_DOT}.tar.gz; \
    echo "${OPENSSL_HASH}  openssl-${OPENSSL_VERSION_DOT}.tar.gz" | sha256sum -c; \
    tar xaf openssl-${OPENSSL_VERSION_DOT}.tar.gz; \
    cd openssl-${OPENSSL_VERSION_DOT}; \
    ./config --prefix=/opt/openssl --openssldir=/opt/openssl shared zlib; \
    make; \
    make install_sw; \
    cd ..; \
    rm -rf openssl-${OPENSSL_VERSION_DOT} openssl-${OPENSSL_VERSION_DOT}.tar.gz

WORKDIR /src/zano
COPY zano/ /src/zano

RUN set -eux; \
    mkdir -p build; \
    cd build; \
    BOOST_ROOT=${BOOST_ROOT} OPENSSL_ROOT_DIR=${OPENSSL_ROOT_DIR} cmake \
      -D BUILD_GUI=FALSE \
      -D DISABLE_TOR=TRUE \
      -D BOOST_ROOT=${BOOST_ROOT} \
      -D BOOST_INCLUDEDIR=${BOOST_ROOT}/include \
      -D BOOST_LIBRARYDIR=${BOOST_ROOT}/lib \
      ..; \
    echo "make_job_slots=${MAKE_JOBS}"; \
    make -j ${MAKE_JOBS} daemon simplewallet

FROM zano-build AS pool-build

ARG NODE_VERSION=14.21.3
ARG NODE_SHA256=05c08a107c50572ab39ce9e8663a2a2d696b5d262d5bd6f98d84b997ce932d9a

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        git \
        gnupg \
        libssl-dev \
        libzmq3-dev \
        pkg-config \
        python3 \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    node_dist="node-v${NODE_VERSION}-linux-x64"; \
    curl -fsSLO "https://nodejs.org/dist/v${NODE_VERSION}/${node_dist}.tar.xz"; \
    echo "${NODE_SHA256}  ${node_dist}.tar.xz" | sha256sum -c -; \
    tar -xJf "${node_dist}.tar.xz" -C /usr/local --strip-components=1; \
    rm -f "${node_dist}.tar.xz"; \
    node --version; \
    npm --version

WORKDIR /src/pool
COPY zano-pool/ /src/pool

ENV npm_config_unsafe_perm=true
ENV npm_config_python=/usr/bin/python3
ENV BOOST_ROOT=/opt/boost
ENV CPPFLAGS="-I/opt/boost/include"
ENV CFLAGS="-I/opt/boost/include"
ENV CXXFLAGS="-I/opt/boost/include"
ENV LDFLAGS="-L/opt/boost/lib"
ENV LIBRARY_PATH="/opt/boost/lib"
ENV LD_LIBRARY_PATH="/opt/boost/lib"

RUN set -eux; \
    npm install

FROM ubuntu:20.04

ARG NODE_VERSION=14.21.3
ARG NODE_SHA256=05c08a107c50572ab39ce9e8663a2a2d696b5d262d5bd6f98d84b997ce932d9a

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        gnupg \
        libicu66 \
        libssl1.1 \
        libzmq5 \
        netcat-openbsd \
        redis-server \
        supervisor \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    node_dist="node-v${NODE_VERSION}-linux-x64"; \
    curl -fsSLO "https://nodejs.org/dist/v${NODE_VERSION}/${node_dist}.tar.xz"; \
    echo "${NODE_SHA256}  ${node_dist}.tar.xz" | sha256sum -c -; \
    tar -xJf "${node_dist}.tar.xz" -C /usr/local --strip-components=1; \
    rm -f "${node_dist}.tar.xz"; \
    node --version; \
    npm --version

WORKDIR /opt

COPY --from=zano-build /opt/boost /opt/boost
COPY --from=zano-build /src/zano/build/src/zanod /opt/zano/zanod
COPY --from=zano-build /src/zano/build/src/simplewallet /opt/zano/simplewallet

COPY --from=pool-build /src/pool /opt/pool

COPY supervisord.conf /etc/supervisor/supervisord.conf
COPY scripts/start-wallet.sh /opt/scripts/start-wallet.sh
COPY scripts/start-pool.sh /opt/scripts/start-pool.sh

RUN set -eux; \
    chmod +x /opt/scripts/start-wallet.sh /opt/scripts/start-pool.sh

ENV LD_LIBRARY_PATH="/opt/boost/lib"

VOLUME ["/data/zano", "/data/wallet", "/data/redis", "/config", "/opt/pool/logs"]

EXPOSE 11121 3336 3337 3338 2117

ENTRYPOINT ["/usr/bin/supervisord", "-n", "-c", "/etc/supervisor/supervisord.conf"]
