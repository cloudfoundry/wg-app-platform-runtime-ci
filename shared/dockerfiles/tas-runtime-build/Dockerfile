# @AI-Generated
# Generated in whole or in part by Cursor with a mix of different LLM models (Auto select mode)
# Description:
# 2026-04-28: Add GitHub API error handling and rate limit tracking helper function
FROM ubuntu:jammy

ARG TARGETARCH

LABEL org.cloudfoundry.tas-runtime-build.dockerfile.url="https://github.com/cloudfoundry/wg-app-platform-runtime-ci/blob/main/shared/dockerfiles/tas-runtime-build/Dockerfile"
LABEL org.cloudfoundry.tas-runtime-build.notes.md="Main image used for testing all tests in this repo that doesn't require a DB"

RUN \
  export DEBIAN_FRONTEND=noninteractive && \
  apt-get update -y && apt-get install --assume-yes --no-install-recommends \
    apparmor \
    ansible \
    bsdextrautils \
    build-essential \
    ca-certificates \
    curl \
    dnsutils \
    dnsmasq \
    dos2unix \
    file \
    flex \
    fuse \
    gettext \
    git \
    gpg \
    graphviz \
    htop \
    iproute2 \
    iptables \
    iputils-ping \
    jq \
    kmod \
    libfontconfig1-dev \
    libfreetype6 \
    libjpeg-dev \
    libpcap-dev \
    libpng-dev \
    libpython3-dev \
    libreadline-dev\
    libseccomp-dev \
    libssl-dev \
    libxml2-dev \
    libxslt-dev \
    libyaml-dev \
    lsof \
    mkisofs \
    mercurial \
    mingw-w64 \
    netcat \
    netcat-openbsd \
    net-tools \
    nginx \
    openssh-client \
    openssl \
    pandoc \
    psmisc \
    python3-pip \
    python3-venv \
    rsync \
    rsyslog \
    ssh \
    strace \
    sudo \
    uidmap \
    unzip \
    vim \
    wget \
    xfsprogs \
    xorriso \
    zip \
    zlib1g-dev

# arm64 cross toolchain (amd64 images only) used by garden-runc-release to
# cross-compile the arm64 standalone gdn and all of its bundled assets.
RUN \
  if [ "${TARGETARCH}" = "amd64" ]; then \
    export DEBIAN_FRONTEND=noninteractive && \
    apt-get update -y && apt-get install --assume-yes --no-install-recommends \
      gcc-aarch64-linux-gnu \
      gperf \
      libc6-dev-arm64-cross && \
    rm -rf /var/lib/apt/lists/*; \
  fi

RUN pip install ansible

# Helper script for GitHub API calls with error handling and rate limit tracking
RUN cat <<'EOF' > /usr/local/bin/github_api_call
#!/bin/bash
url="$1"
description="$2"

echo "Making GitHub API call: $description" >&2

# Capture both response and headers
response_file=$(mktemp)
headers_file=$(mktemp)

# Make request with headers and response separation
http_code=$(curl -s -w "%{http_code}" -D "$headers_file" "$url" -o "$response_file")

# Extract rate limit info from headers
rate_remaining=$(grep -i "x-ratelimit-remaining:" "$headers_file" | head -1 | cut -d: -f2 | tr -d ' \r\n' || echo "unknown")
rate_reset=$(grep -i "x-ratelimit-reset:" "$headers_file" | head -1 | cut -d: -f2 | tr -d ' \r\n' || echo "unknown")

echo "Rate limit remaining: $rate_remaining" >&2
echo "Rate limit resets at: $(date -d @$rate_reset 2>/dev/null || echo $rate_reset)" >&2

# Check if request succeeded
if [[ "$http_code" == "200" ]]; then
  # GitHub API response should be valid JSON, just validate and return it
  if jq empty "$response_file" 2>/dev/null; then
    cat "$response_file"  # Return JSON response to stdout
  else
    echo "ERROR: GitHub API returned invalid JSON" >&2
    echo "Response size: $(wc -c < "$response_file") chars" >&2
    echo "First 500 chars of response (hex dump):" >&2 
    head -c 500 "$response_file" | hexdump -C >&2
    echo "JQ error output:" >&2
    jq empty "$response_file" 2>&1 >&2 || true
    rm -f "$response_file" "$headers_file"
    exit 1
  fi
else
  echo "ERROR: GitHub API call failed with HTTP $http_code" >&2
  echo "Response headers:" >&2
  cat "$headers_file" >&2
  echo "Response body:" >&2
  cat "$response_file" >&2
  
  # Clean up and exit
  rm -f "$response_file" "$headers_file"
  exit 1
fi

# Clean up temp files
rm -f "$response_file" "$headers_file"
EOF
RUN chmod +x /usr/local/bin/github_api_call

# APT/DEB/GPG Config for extra APT repos + pkgs
#    Terraform CLI
RUN \
  curl -L "https://apt.releases.hashicorp.com/gpg" | gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg; \
  echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(cat /etc/os-release | grep VERSION_CODENAME | cut -d '=' -f 2) main" | tee /etc/apt/sources.list.d/hashicorp.list; \
  apt-get update && apt-get install --assume-yes --no-install-recommends terraform packer

#    gCloud CLI / SDK
RUN \
  curl -L "https://packages.cloud.google.com/apt/doc/apt-key.gpg" | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg; \
  echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" | tee -a /etc/apt/sources.list.d/google-cloud-sdk.list; \
  apt-get update && apt-get install --assume-yes --no-install-recommends google-cloud-cli

#    GitHub CLI
RUN \
  curl -L "https://cli.github.com/packages/githubcli-archive-keyring.gpg" -o /usr/share/keyrings/githubcli-archive-keyring.gpg; \
  chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg; \
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list; \
  apt-get update && apt-get install --assume-yes --no-install-recommends gh

#    crane
RUN \
  if [ "${TARGETARCH}" = "amd64" ]; then crane_arch="x86_64"; else crane_arch="arm64"; fi; \
  releases_json=$(github_api_call "https://api.github.com/repos/google/go-containerregistry/releases/latest" "go-containerregistry latest release") && \
  url="$(printf '%s' "$releases_json" | jq -r --arg target_arch "${crane_arch}" '.assets[] | select((.name | contains("Linux")) and (.name | contains($target_arch)) and (.name | contains("tar.gz"))).browser_download_url')" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/crane /usr/local/bin/crane

# Downloaded Utilities
#    cf cli
RUN \
  if [ "${TARGETARCH}" = "amd64" ]; then cf_arch="linux64"; else cf_arch="linuxarm64"; fi; \
  releases_json=$(github_api_call "https://api.github.com/repos/cloudfoundry/cli/releases/latest" "cloudfoundry cli latest release") && \
  cf_cli_version="$(printf '%s' "$releases_json" | jq -r '.name' | sed 's/v//g')" && \
  url="https://packages.cloudfoundry.org/stable?release=${cf_arch}-binary&version=${cf_cli_version}&source=github-rel" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/cf8 /usr/local/bin/cf8 && ln -sf /usr/local/bin/cf8 /usr/local/bin/cf
#    bosh cli
RUN \
  releases_json=$(github_api_call "https://api.github.com/repos/cloudfoundry/bosh-cli/releases/latest" "bosh-cli latest release") && \
  url="$(printf '%s' "$releases_json" | jq -r --arg target_arch "${TARGETARCH}" '.assets[] | select((.name | contains("linux")) and (.name | contains($target_arch))).browser_download_url')" && \
  curl -L "${url}" -o /tmp/bosh && \
  install /tmp/bosh /usr/local/bin/bosh

#    bosh bootloader (BBL)
RUN \
  releases_json=$(github_api_call "https://api.github.com/repos/cloudfoundry/bosh-bootloader/releases/latest" "bosh-bootloader latest release") && \
  url="$(printf '%s' "$releases_json" | jq -r --arg target_arch "${TARGETARCH}" '.assets[] | select((.name | contains("linux")) and (.name | contains($target_arch))).browser_download_url')" && \
  curl -L "${url}" -o /tmp/bbl && \
  install /tmp/bbl /usr/local/bin/bbl

#    Routing API CLI (rtr)
RUN \
  url="$(curl -s https://api.github.com/repos/cloudfoundry/routing-api-cli/releases | jq -r --arg target_arch "${TARGETARCH}" '.[0].assets[] | select((.name | contains("linux")) and (.name | contains($target_arch))).browser_download_url')" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/rtr-linux-${TARGETARCH} /usr/local/bin/rtr

#    OM Cli
RUN \
  url="$(curl -s https://api.github.com/repos/pivotal-cf/om/releases | jq -r --arg target_arch "${TARGETARCH}" '[.[] | select(.prerelease != true)][0].assets[] | select((.name | contains("linux")) and (.name | contains("tar"))and (.name | contains($target_arch))).browser_download_url')" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/om /usr/local/bin/om


#    aws cli
RUN \
  if [ "${TARGETARCH}" = "amd64" ]; then aws_arch="x86_64"; else aws_arch="aarch64"; fi; \
  curl -L "https://awscli.amazonaws.com/awscli-exe-linux-$aws_arch.zip" -o /tmp/awscliv2.zip; \
  cd /tmp; \
    unzip awscliv2.zip; \
    ./aws/install

#    YTT
RUN \
  url="$(curl -s https://api.github.com/repos/carvel-dev/ytt/releases | jq -r --arg target_arch "${TARGETARCH}" '.[0].assets[] | select(.name == "ytt-linux-" + $target_arch).browser_download_url')" && \
  curl -L "${url}" -o /tmp/ytt && \
  install /tmp/ytt /usr/local/bin/ytt

#    grype
RUN \
  url="$(curl -s https://api.github.com/repos/anchore/grype/releases | jq -r --arg target_arch "${TARGETARCH}" '.[0].assets[] | select((.name | contains("linux")) and (.name | contains("tar")) and (.name | contains($target_arch))).browser_download_url')" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/grype /usr/local/bin/grype

#    syft
RUN \
  url="$(curl -s https://api.github.com/repos/anchore/syft/releases | jq -r --arg target_arch "${TARGETARCH}" '.[0].assets[] | select((.name | contains("linux")) and (.name | contains("tar")) and (.name | contains($target_arch))).browser_download_url')" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/syft /usr/local/bin/syft

#    yq
RUN \
  url="$(curl -s https://api.github.com/repos/mikefarah/yq/releases | jq -r --arg target_arch "${TARGETARCH}" '.[0].assets[] | select((.name | contains("linux")) and (.name | contains("tar")) and (.name | contains($target_arch)) ).browser_download_url')" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/yq_linux_${TARGETARCH} /usr/local/bin/yq


#    lychee
# Pin to v0.23.0 due to GLIBC compatibility with Ubuntu Jammy (22.04).
# Ubuntu Jammy ships with GLIBC 2.35, but lychee v0.24.0+ requires GLIBC 2.38/2.39.
# Can unpin when we upgrade base image to Ubuntu Noble (24.04) or later.
RUN \
  if [ "${TARGETARCH}" = "amd64" ]; then lychee_arch="x86_64"; else lychee_arch="aarch64"; fi; \
  url="https://github.com/lycheeverse/lychee/releases/download/lychee-v0.23.0/lychee-${lychee_arch}-unknown-linux-gnu.tar.gz" && \
  echo "${url}" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/lychee /usr/local/bin/lychee

# install govc
RUN \
  if [ "${TARGETARCH}" = "amd64" ]; then arch="x86_64"; else arch="arm64"; fi; \
  url="$(curl -s https://api.github.com/repos/vmware/govmomi/releases | jq -r --arg arch "$arch" '.[0].assets[] | select((.name | contains("Linux")) and (.name | contains($arch)) and (.name | contains("govc")) ).browser_download_url')" && \
  echo "${url}" && \
  curl -L "${url}" | tar -xz -C /tmp/ && \
  install /tmp/govc /usr/local/bin/govc

#   cleanup afterwards
RUN \
  rm -rf /tmp/*; \
  chmod 1777 /tmp

# Install Programming Languages
#    golang
ARG GO_VERSION
RUN rm -rf /usr/local/go
RUN wget -qO- "https://dl.google.com/go/go${GO_VERSION}.linux-${TARGETARCH}.tar.gz" | tar -C /usr/local -xzf -
ENV PATH=$PATH:/usr/local/go/bin:/root/go/bin
RUN go install github.com/square/certstrap@latest
RUN go install github.com/onsi/ginkgo/v2/ginkgo@latest
RUN go install github.com/stephendotcarter/unpack@latest
RUN go install github.com/geofffranks/gosub@2b4e807
RUN go install github.com/cloudfoundry/uptimer@latest
RUN go install github.com/pivotal-cf/kiln@latest
RUN go install golang.org/x/vuln/cmd/govulncheck@latest

#    staticcheck
# Diagnostic: capture the raw GitHub API response for this call so we can see
# the actual HTTP status/rate-limit headers/body if the build fails here again.
# TODO: remove once root cause of the staticcheck jq failure is confirmed.
RUN \
  curl -s -D - -o /tmp/staticcheck-releases.json -w "HTTP_STATUS:%{http_code}\n" https://api.github.com/repos/dominikh/go-tools/releases || true; \
  echo "--- response body ---"; cat /tmp/staticcheck-releases.json || true

RUN \
  staticcheck_version="$(curl -s https://api.github.com/repos/dominikh/go-tools/releases | jq -r '.[0].tag_name')" && \
  go install "honnef.co/go/tools/cmd/staticcheck@$staticcheck_version"

#    credhub cli
RUN \
  credhub_version="$(curl -s https://api.github.com/repos/cloudfoundry/credhub-cli/releases | jq -r '.[0].tag_name')" && \
  go install "code.cloudfoundry.org/credhub-cli@$credhub_version" && \
  mv "$(which credhub-cli)" "$(dirname "$(which credhub-cli)")/credhub"

# nats-server cli
#
RUN \
  nats_url="$(curl -s https://api.github.com/repos/nats-io/nats-server/releases | jq -r --arg arch "$TARGETARCH" '.[0].assets[] | select((.name | contains("-linux-")) and (.name | contains($arch)) and (.name | contains(".tar.gz"))).browser_download_url')" && \
  curl -L "${nats_url}" | tar -zx --strip-components=1 --wildcards -C /usr/local/bin '*/nats-server'

#    ruby
ARG RUBY_INSTALLER_VERSION
RUN curl -L "https://github.com/postmodern/ruby-install/archive/v${RUBY_INSTALLER_VERSION}.tar.gz" | tar -zx -C /tmp/ && \
  cd "/tmp/ruby-install-${RUBY_INSTALLER_VERSION}" && \
  make install

ARG RUBY_VERSION
# ldconfig.real (called by libc-bin's post-install trigger) segfaults under QEMU arm64 emulation.
# Replace with a no-op; ldconfig just rebuilds the shared library cache which isn't needed here.
RUN ln -sf /bin/true /sbin/ldconfig.real
RUN ruby-install ruby "${RUBY_VERSION}" -- --disable-install-rdoc
ENV PATH ${PATH}:/root/.gem/ruby/${RUBY_VERSION}/bin:/opt/rubies/ruby-${RUBY_VERSION}/lib/ruby/gems/${RUBY_VERSION}/bin:/opt/rubies/ruby-${RUBY_VERSION}/bin
RUN \
  gem install \
    bundler \
    cf-uaac \
    debugger-ruby_core_source

# Delete apt caches after intalling everything (especially ruby which does its own apt stuff apparently)
RUN rm -rf /var/lib/apt/lists/*

RUN groupadd -g 5000 nonroot && useradd -ms /bin/bash -u 5000 -g 5000 nonroot

CMD /bin/bash
