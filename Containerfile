# =============================================================================
# Colosseum EKS Node Image — Fedora 44 bootc
# Component: Explorator / Tribunus node pool base
# Registry:  ghcr.io/davdunc/colosseum-eks-node:f44
#
# Build:
#   podman build -t ghcr.io/davdunc/colosseum-eks-node:f44 .
#
# Promote to AMI:
#   ./build-ami.sh
# =============================================================================

FROM quay.io/fedora/fedora-bootc:44

LABEL org.opencontainers.image.title="Colosseum EKS Node"
LABEL org.opencontainers.image.description="Fedora 44 bootc image for EKS worker nodes (Colosseum trading infrastructure)"
LABEL org.opencontainers.image.source="https://github.com/davdunc/colosseum-eks-node"
LABEL org.opencontainers.image.version="44.0.1"
LABEL org.opencontainers.image.vendor="Gamma Grove Trading LLC"

# ---------------------------------------------------------------------------
# 1. EKS-required packages
#    - containerd 2.x  (ships in F44; satisfies k8s 1.35+ requirement)
#    - runc             (OCI runtime)
#    - iptables-nft     (VPC CNI requires netfilter)
#    - amazon-ec2-utils (NVMe symlinks, instance identity)
#    - amazon-ssm-agent (Session Manager / Systems Manager)
#    - ec2-instance-connect
#    - aws-cli v2       (bootstrap scripts, IMDSv2 token fetch)
#    - socat            (kubelet port-forward support)
#    - conntrack-tools  (kube-proxy)
#    - ipset            (iptables-based CNI modes)
#    - nfs-utils        (PVC RWX via EFS CSI)
#    - jq               (user-data parsing)
# ---------------------------------------------------------------------------
RUN dnf install -y \
        containerd \
        runc \
        iptables-nft \
        amazon-ec2-utils \
        amazon-ssm-agent \
        ec2-instance-connect \
        socat \
        conntrack-tools \
        ipset \
        nfs-utils \
        jq \
        curl \
        tar \
        unzip \
    && dnf clean all \
    && rm -rf /var/cache/dnf

# ---------------------------------------------------------------------------
# 2. AWS CLI v2 (dnf ships v1; EKS bootstrap tooling expects v2)
# ---------------------------------------------------------------------------
RUN ARCH=$(uname -m) && \
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${ARCH}.zip" -o /tmp/awscliv2.zip && \
    unzip -q /tmp/awscliv2.zip -d /tmp && \
    /tmp/aws/install --bin-dir /usr/local/bin --install-dir /usr/local/aws-cli && \
    rm -rf /tmp/aws /tmp/awscliv2.zip

# ---------------------------------------------------------------------------
# 3. kubelet + kubectl — pulled from the EKS S3 bucket at image build time.
#    Pin K8S_VERSION at build; update by rebuilding the image (bootc model).
#    Binary bucket mirrors: s3://amazon-eks/<version>/<date>/bin/linux/<arch>/
# ---------------------------------------------------------------------------
ARG K8S_VERSION=1.33
ARG K8S_BUILD_DATE=2025-05-01
ARG ARCH=x86_64

RUN ARCH_SHORT=$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/') && \
    BASE="https://s3.us-west-2.amazonaws.com/amazon-eks/${K8S_VERSION}/${K8S_BUILD_DATE}/bin/linux/${ARCH_SHORT}" && \
    curl -fsSL "${BASE}/kubelet"         -o /usr/local/bin/kubelet && \
    curl -fsSL "${BASE}/kubectl"         -o /usr/local/bin/kubectl && \
    curl -fsSL "${BASE}/aws-iam-authenticator" -o /usr/local/bin/aws-iam-authenticator && \
    chmod +x /usr/local/bin/kubelet /usr/local/bin/kubectl /usr/local/bin/aws-iam-authenticator

# ---------------------------------------------------------------------------
# 4. containerd configuration (cgroup v2 / systemd driver)
#    Fedora 44 uses cgroup v2 + systemd by default — this must match.
# ---------------------------------------------------------------------------
RUN mkdir -p /etc/containerd
COPY containerd-config.toml /etc/containerd/config.toml

# ---------------------------------------------------------------------------
# 5. Kernel module pre-load for networking
# ---------------------------------------------------------------------------
COPY modules-eks.conf /etc/modules-load.d/eks.conf

# ---------------------------------------------------------------------------
# 6. sysctl tuning for Kubernetes networking
# ---------------------------------------------------------------------------
COPY sysctl-eks.conf /etc/sysctl.d/99-eks.conf

# ---------------------------------------------------------------------------
# 7. Disable nm-cloud-setup — causes VPC routing conflicts on EKS nodes
#    (same issue as RHEL; the service ships on Fedora too)
# ---------------------------------------------------------------------------
RUN systemctl disable nm-cloud-setup.service nm-cloud-setup.timer || true

# ---------------------------------------------------------------------------
# 8. Enable services needed at boot
# ---------------------------------------------------------------------------
RUN systemctl enable containerd amazon-ssm-agent

# ---------------------------------------------------------------------------
# 9. kubelet systemd unit
#    User data (nodeadm / bootstrap.sh) manages the actual kubelet args.
#    We only install the unit; bootstrap fills /etc/kubernetes/kubelet/config.
# ---------------------------------------------------------------------------
COPY kubelet.service /etc/systemd/system/kubelet.service
COPY kubelet.env     /etc/sysconfig/kubelet
RUN systemctl enable kubelet

# ---------------------------------------------------------------------------
# 10. EKS bootstrap helper directories
# ---------------------------------------------------------------------------
RUN mkdir -p \
        /etc/kubernetes/kubelet \
        /etc/kubernetes/pki \
        /var/lib/kubelet \
        /var/lib/kubernetes \
        /opt/cni/bin \
        /etc/cni/net.d

# ---------------------------------------------------------------------------
# 11. IMDSv2 — set hop limit=2 so pods can reach IMDS for credentials.
#     Done via cloud-init drop-in; the actual metadata hop limit must also
#     be set in the EC2 launch template (HttpPutResponseHopLimit=2).
# ---------------------------------------------------------------------------
COPY imds-hop-limit.cfg /etc/cloud/cloud.cfg.d/99-eks-imds.cfg

# ---------------------------------------------------------------------------
# 12. Kernel command line — NVMe timeout, unified cgroup hierarchy (already
#     default on F44, but explicit is better for EKS node stability).
# ---------------------------------------------------------------------------
RUN rpm-ostree kargs --append \
    "nvme_core.io_timeout=4294967295" \
    "systemd.unified_cgroup_hierarchy=1" \
    || true
# Note: kargs may not apply inside the build context (no ostree commit yet).
# The equivalent is set in bootc-image-builder config.toml kernel.append.
