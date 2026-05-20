# colosseum-eks-node

**Fedora 44 bootc image for Amazon EKS worker nodes**
*Colosseum trading infrastructure — Gamma Grove Trading LLC*

Builds an immutable, version-controlled EKS node AMI from a Fedora 44 bootable
container image using `bootc-image-builder`. Updates are applied by rebuilding
the container image and re-running the AMI pipeline — no in-place patching.

---

## Repository layout

```
.
├── Containerfile               # bootc container image definition
├── containerd-config.toml      # containerd 2.x config (cgroup v2/systemd)
├── config.toml                 # bootc-image-builder AMI customizations
├── modules-eks.conf            # kernel module pre-load (overlay, br_netfilter)
├── sysctl-eks.conf             # sysctl tuning for Kubernetes networking
├── kubelet.service             # kubelet systemd unit
├── kubelet.env                 # /etc/sysconfig/kubelet (populated by nodeadm)
├── imds-hop-limit.cfg          # cloud-init IMDS config for pod credential access
├── nodeconfig.yaml             # EKS launch template user-data template (nodeadm)
├── build-ami.sh                # Build + push container, then invoke BIB → AMI
├── colosseum-eks-build.container  # Podman quadlet for systemd-managed builds
└── colosseum-eks-build.timer      # Weekly timer for automated AMI rebuilds
```

---

## Quick start

### 1. Build and push the container image

```bash
podman build \
  --build-arg K8S_VERSION=1.33 \
  -t ghcr.io/davdunc/colosseum-eks-node:f44 .

podman push ghcr.io/davdunc/colosseum-eks-node:f44
```

### 2. Convert to AMI

```bash
# Set your S3 bucket
export AMI_BUCKET=colosseum-eks-ami-builds

chmod +x build-ami.sh
./build-ami.sh 1.33 us-east-1
```

The script outputs the AMI ID on completion.

### 3. Use in an EKS managed node group (Terraform sketch)

```hcl
resource "aws_launch_template" "colosseum_eks_node" {
  name_prefix   = "colosseum-eks-node-"
  image_id      = "ami-XXXXXXXXXXXXXXXXX"  # from build-ami.sh output

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"   # IMDSv2
    http_put_response_hop_limit = 2            # pods need IMDS access
  }

  user_data = base64encode(templatefile("nodeconfig.yaml", {
    cluster_name     = module.eks.cluster_name
    cluster_endpoint = module.eks.cluster_endpoint
    cluster_ca       = module.eks.cluster_certificate_authority_data
  }))
}
```

---

## Key design decisions

| Decision | Rationale |
|---|---|
| Fedora 44 bootc base | Upstream of RHEL; cgroup v2 default; btrfs /boot; containerd 2.x |
| bootc-image-builder | Integrates with Colosseum Podman/quadlet workflow; immutable AMI |
| containerd 2.x | Required for Kubernetes 1.36+; ships in Fedora 44 |
| `SystemdCgroup = true` | Fedora uses cgroup v2; kubelet + containerd must agree |
| `nm-cloud-setup` disabled | VPC routing conflict (same as RHEL EKS nodes) |
| `HttpPutResponseHopLimit=2` | Required for pods to reach IMDS for EKS Pod Identity / IRSA |
| nodeadm user-data | Replaces legacy `bootstrap.sh`; required for k8s 1.32+ |
| Weekly quadlet timer | Automated AMI refresh outside market hours (Sun 02:00 UTC) |

---

## Kubernetes version support

The `K8S_VERSION` build arg pins the kubelet/kubectl binaries sourced from the
EKS S3 bucket. Supported versions align with EKS standard support. Update by
rebuilding the image.

| K8s | cgroup v1 | containerd 1.x | Notes |
|-----|-----------|----------------|-------|
| 1.33 | ✅ | ✅ | Current (May 2026) |
| 1.34 | ✅ | ✅ | cgroup driver auto-detection |
| 1.35 | ❌ | ❌ | cgroup v2 required; containerd 2.x required |

Fedora 44 is forward-compatible through at least 1.35.

---

## Automated rebuild (Podman quadlet)

Install on your build host (must have Podman + AWS credentials):

```bash
sudo cp colosseum-eks-build.container colosseum-eks-build.timer \
    /etc/containers/systemd/
sudo mkdir -p /etc/colosseum/eks-node
sudo cp config.toml /etc/colosseum/eks-node/

systemctl daemon-reload
systemctl enable --now colosseum-eks-build.timer

# Manual trigger:
systemctl start colosseum-eks-build.service
journalctl -u colosseum-eks-build -f
```

---

## Related Colosseum components

- **Explorator** — data ingestion; may run as a pod on this node pool
- **Tribunus** — IB account monitoring dashboard (Python 3.14 / ibapi)
- **tiro-signal** — signal detection; GPU node pool preferred but CPU fallback here
- **Praefectus** — supervisor agent; runs outside EKS (quadlet on desktop)
