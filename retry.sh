#!/usr/bin/env bash
# ATM11 Oracle Always Free capacity retry — GitHub Actions edition.
# One bounded run: rotates Ashburn AD-1/2/3 until MAX_RUNTIME_SECONDS,
# then exits 0 ("no capacity yet") so scheduled runs stay green.
# Creates exactly: Ubuntu 24.04 ARM, VM.Standard.A1.Flex 2 OCPU / 12 GB,
# 100 GB boot volume, public IPv4. Duplicate-guarded: if atm11-server
# already exists, reports it and creates nothing.
#
# Required env:
#   OCI_TENANCY_OCID   tenancy OCID (GitHub secret)
#   SSH_PUBLIC_KEY     contents of atm11_key.pub (GitHub secret)
# OCI CLI auth comes from ~/.oci/config written by the workflow.
set -u

REGION="${OCI_REGION:-us-ashburn-1}"
OCI="oci --region $REGION"
NAME="atm11-server"
MAX_RUNTIME_SECONDS="${MAX_RUNTIME_SECONDS:-600}"
DEADLINE=$((SECONDS + MAX_RUNTIME_SECONDS))

echo "== ATM11 Oracle retry (GitHub Actions) =="
echo "Region: $REGION | VM.Standard.A1.Flex 2 OCPU / 12 GB | Ubuntu 24.04 ARM"
echo "Run budget: ${MAX_RUNTIME_SECONDS}s"

C="${OCI_TENANCY_OCID:-}"
C="$(printf '%s' "$C" | tr -d '[:space:]')"
case "$C" in *=*) C="${C#*=}";; esac
C="${C#\"}"; C="${C%\"}"; C="${C#\'}"; C="${C%\'}"
if [ -z "$C" ]; then
  echo "ERROR: OCI_TENANCY_OCID secret is not set."
  exit 1
fi
if [ -z "${SSH_PUBLIC_KEY:-}" ]; then
  echo "ERROR: SSH_PUBLIC_KEY secret is not set."
  exit 1
fi
mkdir -p "$HOME/.oci"
printf '%s\n' "$SSH_PUBLIC_KEY" > /tmp/atm11_key.pub
if ! ssh-keygen -l -f /tmp/atm11_key.pub >/dev/null 2>&1; then
  echo "ERROR: SSH_PUBLIC_KEY does not look like a valid public key."
  echo "Paste the full one-line contents of ~/atm11_key.pub from Cloud Shell."
  exit 1
fi

report_success() {
  # $1 = public IP or "pending", $2 = note
  echo "SUCCESS: $2"
  echo "Public IP: $1"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      echo "success=true"
      echo "public_ip=$1"
    } >> "$GITHUB_OUTPUT"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "## atm11-server is up"
      echo ""
      echo "- Public IP: \`$1\`"
      echo "- Minecraft address: \`$1:25565\`"
      echo "- SSH from Cloud Shell: \`ssh -i ~/atm11_key ubuntu@$1\`"
      echo ""
      echo "Disable this workflow now (Actions tab > Oracle capacity retry > ... > Disable workflow)."
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}

# --- Duplicate guard --------------------------------------------------------
EXISTING=$($OCI compute instance list --compartment-id "$C" --display-name "$NAME" \
  --query 'data[?"lifecycle-state"!=`TERMINATED`].id | [0]' --raw-output 2>/dev/null)
if [ -n "$EXISTING" ] && [ "$EXISTING" != "null" ]; then
  IP=$($OCI compute instance list-vnics --instance-id "$EXISTING" \
    --query 'data[0]."public-ip"' --raw-output 2>/dev/null)
  report_success "${IP:-pending}" "Instance '$NAME' already exists ($EXISTING). Not creating a duplicate."
  exit 0
fi

# --- Availability domains ---------------------------------------------------
AD_JSON=$($OCI iam availability-domain list --compartment-id "$C" \
  --query 'data[].name' --raw-output 2>/tmp/ad_err.txt)
mapfile -t ADS < <(printf '%s' "$AD_JSON" | python3 -c 'import json,sys
try:
    [print(x) for x in json.load(sys.stdin)]
except Exception:
    pass')
if [ "${#ADS[@]}" -eq 0 ]; then
  echo "ERROR: no availability domains returned. OCI said (sanitized):"
  sed -E 's/ocid1\.[A-Za-z0-9._-]+/[ocid]/g; s/([0-9a-f]{2}:){10,}[0-9a-f]{2}/[fingerprint]/g' /tmp/ad_err.txt | head -20
  echo "Usual causes: OCI_USER_OCID / OCI_FINGERPRINT / OCI_PRIVATE_KEY do not"
  echo "match the API key added in Oracle, the private key lost its line"
  echo "breaks when pasted, or the key was downloaded but never Added."
  exit 1
fi
echo "Availability domains: ${ADS[*]}"

# --- Ubuntu 24.04 ARM image -------------------------------------------------
IMAGE_ID=$($OCI compute image list --compartment-id "$C" \
  --operating-system "Canonical Ubuntu" --operating-system-version "24.04" \
  --shape "VM.Standard.A1.Flex" --sort-by TIMECREATED --sort-order DESC \
  --query 'data[0].id' --raw-output 2>/dev/null)
IMAGE_NAME=$($OCI compute image list --compartment-id "$C" \
  --operating-system "Canonical Ubuntu" --operating-system-version "24.04" \
  --shape "VM.Standard.A1.Flex" --sort-by TIMECREATED --sort-order DESC \
  --query 'data[0]."display-name"' --raw-output 2>/dev/null)
if [ -z "$IMAGE_ID" ] || [ "$IMAGE_ID" = "null" ]; then
  echo "ERROR: no Canonical Ubuntu 24.04 image found for A1.Flex."
  exit 1
fi
echo "Image: $IMAGE_NAME"

# --- Public subnet (reuse existing, else create VCN + IGW + subnet) --------
SUBNET_ID=$($OCI network subnet list --compartment-id "$C" \
  --query 'data[?"prohibit-public-ip-on-vnic"==`false`].id | [0]' --raw-output 2>/dev/null)

if [ -z "$SUBNET_ID" ] || [ "$SUBNET_ID" = "null" ]; then
  echo "No public subnet found - creating VCN, internet gateway, and subnet..."
  VCN_ID=$($OCI network vcn create --compartment-id "$C" \
    --cidr-blocks '["10.0.0.0/16"]' --display-name "atm11-vcn" --dns-label "atm11" \
    --wait-for-state AVAILABLE --query 'data.id' --raw-output)
  RT_ID=$($OCI network vcn get --vcn-id "$VCN_ID" \
    --query 'data."default-route-table-id"' --raw-output)
  SL_ID=$($OCI network vcn get --vcn-id "$VCN_ID" \
    --query 'data."default-security-list-id"' --raw-output)
  IGW_ID=$($OCI network internet-gateway create --compartment-id "$C" \
    --vcn-id "$VCN_ID" --is-enabled true --display-name "atm11-igw" \
    --wait-for-state AVAILABLE --query 'data.id' --raw-output)
  $OCI network route-table update --rt-id "$RT_ID" --force \
    --route-rules "[{\"destination\":\"0.0.0.0/0\",\"destinationType\":\"CIDR_BLOCK\",\"networkEntityId\":\"$IGW_ID\"}]" >/dev/null
  $OCI network security-list update --security-list-id "$SL_ID" --force \
    --egress-security-rules '[{"destination":"0.0.0.0/0","protocol":"all","isStateless":false}]' \
    --ingress-security-rules '[{"source":"0.0.0.0/0","protocol":"6","isStateless":false,"tcpOptions":{"destinationPortRange":{"min":22,"max":22}}},{"source":"0.0.0.0/0","protocol":"6","isStateless":false,"tcpOptions":{"destinationPortRange":{"min":25565,"max":25565}}}]' >/dev/null
  SUBNET_ID=$($OCI network subnet create --compartment-id "$C" --vcn-id "$VCN_ID" \
    --cidr-block "10.0.0.0/24" --display-name "atm11-subnet" --dns-label "atm11" \
    --route-table-id "$RT_ID" --security-list-ids "[\"$SL_ID\"]" \
    --prohibit-public-ip-on-vnic false \
    --wait-for-state AVAILABLE --query 'data.id' --raw-output)
  echo "Created subnet with SSH (22) + Minecraft (25565) open."
else
  echo "Reusing existing public subnet."
  echo "Note: port 25565 may still need opening in its security list after launch."
fi

# --- Bounded retry loop -----------------------------------------------------
attempt=0
while [ "$SECONDS" -lt "$DEADLINE" ]; do
  for AD in "${ADS[@]}"; do
    if [ "$SECONDS" -ge "$DEADLINE" ]; then
      break
    fi
    attempt=$((attempt + 1))
    echo "[$(date -u '+%H:%M:%S UTC')] Attempt $attempt in $AD ..."
    OUT=$($OCI compute instance launch \
      --compartment-id "$C" \
      --availability-domain "$AD" \
      --display-name "$NAME" \
      --shape "VM.Standard.A1.Flex" \
      --shape-config '{"ocpus":2,"memoryInGBs":12}' \
      --image-id "$IMAGE_ID" \
      --subnet-id "$SUBNET_ID" \
      --assign-public-ip true \
      --hostname-label "atm11" \
      --boot-volume-size-in-gbs 100 \
      --ssh-authorized-keys-file /tmp/atm11_key.pub \
      --query 'data.id' --raw-output 2>&1)
    RC=$?

    if [ $RC -eq 0 ] && echo "$OUT" | grep -q '^ocid1\.instance'; then
      echo "Instance created in $AD: $OUT"
      echo "Waiting for RUNNING + public IP..."
      IP=""
      for i in $(seq 1 30); do
        STATE=$($OCI compute instance get --instance-id "$OUT" \
          --query 'data."lifecycle-state"' --raw-output 2>/dev/null)
        IP=$($OCI compute instance list-vnics --instance-id "$OUT" \
          --query 'data[0]."public-ip"' --raw-output 2>/dev/null)
        echo "  state=$STATE public-ip=${IP:-pending}"
        if [ "$STATE" = "RUNNING" ] && [ -n "$IP" ] && [ "$IP" != "null" ]; then
          report_success "$IP" "atm11-server created in $AD and RUNNING."
          exit 0
        fi
        sleep 10
      done
      report_success "${IP:-pending}" "Instance created in $AD but IP not confirmed yet. Check the Oracle console; do not re-run blindly."
      exit 0
    fi

    if echo "$OUT" | grep -qi 'capacity'; then
      echo "  Out of capacity in $AD - rotating."
    elif echo "$OUT" | grep -qiE 'too many requests|throttl|429'; then
      echo "  Rate limited - sleeping 120s."
      sleep 120
    else
      echo "  Unexpected error (failing the run so it gets noticed):"
      echo "$OUT"
      exit 1
    fi
    sleep 5
  done
  if [ "$SECONDS" -lt "$DEADLINE" ]; then
    echo "All ADs full. Waiting 30s before next rotation..."
    sleep 30
  fi
done

echo "No capacity this run after $attempt attempts. Next scheduled run will try again."
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "success=false" >> "$GITHUB_OUTPUT"
fi
exit 0
