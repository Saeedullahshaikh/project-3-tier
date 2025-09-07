#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# ------------ CONFIG (change as needed) ------------
REGION="${REGION:-ap-south-1}"
KEY_NAME="${KEY_NAME:-three-tier-demo-key}"
TAG_PREFIX="${TAG_PREFIX:-three-tier-demo}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t2.micro}"
GIT_BACKEND="${GIT_BACKEND:-https://github.com/heroku/node-js-getting-started.git}"
GIT_FRONTEND="${GIT_FRONTEND:-https://github.com/mdn/beginner-html-site-styled.git}"
APP_VERSION="${APP_VERSION:-main}"
DB_NAME="${DB_NAME:-appdb}"
DB_USER="${DB_USER:-appuser}"
DB_PASS="${DB_PASS:-apppass123}"
SSH_CIDR="${SSH_CIDR:-}"   # e.g. "1.2.3.4/32" or leave empty to auto-detect
# ---------------------------------------------------

say(){ echo -e "\n[INFO] $1\n"; }
err(){ echo -e "\n[ERROR] $1\n" >&2; }

# preflight
for cmd in aws jq curl; do
  command -v $cmd >/dev/null 2>&1 || { err "install $cmd and retry"; exit 1; }
done

export AWS_REGION="$REGION"

# Detect SSH CIDR (safer default)
if [ -z "$SSH_CIDR" ]; then
  MY_IP="$(curl -s https://checkip.amazonaws.com || true)"
  if [[ -n "$MY_IP" ]]; then
    SSH_CIDR="${MY_IP}/32"
    say "Auto-detected your IP for SSH: $SSH_CIDR"
  else
    SSH_CIDR="0.0.0.0/0"
    say "Could not detect public IP; using $SSH_CIDR (insecure)"
  fi
fi

# Get latest Ubuntu AMI via SSM
AMI_PARAM="/aws/service/canonical/ubuntu/server/22.04/stable/current/amd64/hvm/ebs-gp2/ami-id"
AMI_ID=$(aws ssm get-parameters --region "$REGION" --names "$AMI_PARAM" --query "Parameters[0].Value" --output text)
say "Using AMI: $AMI_ID"

# Create key pair if not exists
if aws ec2 describe-key-pairs --region "$REGION" --key-names "$KEY_NAME" >/dev/null 2>&1; then
  say "Key $KEY_NAME exists in AWS (will reuse)."
  if [ ! -f "${KEY_NAME}.pem" ]; then
    echo "[WARN] Private key file ${KEY_NAME}.pem not found locally. You cannot SSH without it."
  fi
else
  say "Creating key pair $KEY_NAME..."
  aws ec2 create-key-pair --region "$REGION" --key-name "$KEY_NAME" --query 'KeyMaterial' --output text > "${KEY_NAME}.pem"
  chmod 400 "${KEY_NAME}.pem"
  say "Saved ${KEY_NAME}.pem"
fi

# Get default VPC
DEFAULT_VPC_ID=$(aws ec2 describe-vpcs --region "$REGION" --filters Name=isDefault,Values=true --query "Vpcs[0].VpcId" --output text)
if [[ -z "$DEFAULT_VPC_ID" || "$DEFAULT_VPC_ID" == "None" ]]; then
  err "No default VPC found in $REGION. Create a VPC or switch region."
  exit 1
fi
say "Default VPC: $DEFAULT_VPC_ID"

# create or return existing SG 
create_or_get_sg(){
  local name="$1"; local desc="$2"
  local gid
  gid=$(aws ec2 describe-security-groups --region "$REGION" --filters "Name=group-name,Values=${name}" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || true)
  if [[ -n "$gid" && "$gid" != "None" ]]; then
    echo "$gid"
    return
  fi
  aws ec2 create-security-group --region "$REGION" --group-name "$name" --description "$desc" --vpc-id "$DEFAULT_VPC_ID" --query "GroupId" --output text
}

# create SGs
WEB_SG_ID=$(create_or_get_sg "${TAG_PREFIX}-web-sg" "Web tier SG")
APP_SG_ID=$(create_or_get_sg "${TAG_PREFIX}-app-sg" "App tier SG")
DB_SG_ID=$(create_or_get_sg  "${TAG_PREFIX}-db-sg"  "DB tier SG")
say "SGs: WEB=$WEB_SG_ID APP=$APP_SG_ID DB=$DB_SG_ID"

# security group INGRESS (avoid duplicates)
add_sg_rule() {
  local SG_ID="$1"
  local RULE_JSON="$2"
  aws ec2 authorize-security-group-ingress --region "$REGION" --group-id "$SG_ID" --cli-input-json "$RULE_JSON" 2>/tmp/sg_err.log || {
    grep -q "InvalidPermission.Duplicate" /tmp/sg_err.log && echo "[INFO] Rule already exists, skipping" || cat /tmp/sg_err.log
  }
}

say "Configuring security group ingress rules..."
# Web SG
add_sg_rule "$WEB_SG_ID" '{
  "IpProtocol":"tcp",
  "FromPort":80,
  "ToPort":80,
  "IpRanges":[{"CidrIp":"0.0.0.0/0","Description":"HTTP"}]
}'
add_sg_rule "$WEB_SG_ID" '{
  "IpProtocol":"tcp",
  "FromPort":22,
  "ToPort":22,
  "IpRanges":[{"CidrIp":"'"$SSH_CIDR"'","Description":"SSH (your IP)"}]
}'

# App SG
add_sg_rule "$APP_SG_ID" '{
  "IpProtocol":"tcp",
  "FromPort":3000,
  "ToPort":3000,
  "UserIdGroupPairs":[{"GroupId":"'"$WEB_SG_ID"'","Description":"From web"}]
}'
add_sg_rule "$APP_SG_ID" '{
  "IpProtocol":"tcp",
  "FromPort":22,
  "ToPort":22,
  "IpRanges":[{"CidrIp":"'"$SSH_CIDR"'","Description":"SSH (your IP)"}]
}'

# DB SG
add_sg_rule "$DB_SG_ID" '{
  "IpProtocol":"tcp",
  "FromPort":3306,
  "ToPort":3306,
  "UserIdGroupPairs":[{"GroupId":"'"$APP_SG_ID"'","Description":"From app"}]
}'
add_sg_rule "$DB_SG_ID" '{
  "IpProtocol":"tcp",
  "FromPort":22,
  "ToPort":22,
  "IpRanges":[{"CidrIp":"'"$SSH_CIDR"'","Description":"SSH (your IP)"}]
}'

say "Security group rules configured successfully."

#USER DATA FILES 
say "Writing user data files..."

#db user-data
cat > user-data-db.sh <<'DBUD'
#!/bin/bash
set -e
apt-get update -y
DEBIAN_FRONTEND=noninteractive apt-get install -y mariadb-server
sed -i "s/^bind-address.*/bind-address = 0.0.0.0/" /etc/mysql/mariadb.conf.d/50-server.cnf || true
systemctl enable --now mariadb

DB_NAME="DBNAME_PLACEHOLDER"
DB_USER="DBUSER_PLACEHOLDER"
DB_PASS="DBPASS_PLACEHOLDER"

sudo mysql <<SQL
CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\`;
CREATE USER IF NOT EXISTS '${DB_USER}'@'%' IDENTIFIED BY '${DB_PASS}';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'%';
FLUSH PRIVILEGES;
SQL

cat >/home/ubuntu/db_credentials <<CREDS
DB_NAME=${DB_NAME}
DB_USER=${DB_USER}
DB_PASS=${DB_PASS}
CREDS
chmod 600 /home/ubuntu/db_credentials
chown ubuntu:ubuntu /home/ubuntu/db_credentials
DBUD

# App user-data
cat > user-data-app.sh <<'APPUD'
#!/bin/bash
set -e
apt-get update -y
apt-get install -y git curl build-essential
curl -fsSL https://deb.nodesource.com/setup_lts.x | bash -
apt-get install -y nodejs

mkdir -p /opt/app
cd /opt/app
git clone GIT_BACKEND_PLACEHOLDER src || (cd src && git pull)
cd src || exit 0
git checkout APP_VERSION_PLACEHOLDER || true

cat > /opt/app/src/.env <<ENV
DB_HOST=DB_HOST_PLACEHOLDER
DB_NAME=DBNAME_PLACEHOLDER
DB_USER=DBUSER_PLACEHOLDER
DB_PASS=DBPASS_PLACEHOLDER
PORT=3000
ENV

if [ -f package.json ]; then
  npm install --omit=dev || npm install
fi

if [ ! -f server.js ] && [ ! -f index.js ] && [ ! -f app.js ]; then
  cat > server.js <<'JS'
const express = require('express');
const app = express();
const port = process.env.PORT || 3000;
app.get('/api/health', (req,res)=> res.json({status:'ok'}));
app.listen(port, ()=> console.log('listening', port));
JS
  npm init -y >/dev/null 2>&1 || true
  npm install express >/dev/null 2>&1 || true
fi

cat > /etc/systemd/system/app.service <<'UNIT'
[Unit]
Description=Node App
After=network.target
[Service]
EnvironmentFile=/opt/app/src/.env
WorkingDirectory=/opt/app/src
ExecStart=/usr/bin/node server.js
Restart=on-failure
User=ubuntu
Group=ubuntu
[Install]
WantedBy=multi-user.target
UNIT

chown -R ubuntu:ubuntu /opt/app
systemctl daemon-reload
systemctl enable --now app
APPUD

# web user-data
cat > user-data-web.sh <<'WEBUD'
#!/bin/bash
set -e
apt-get update -y
apt-get install -y git nginx
systemctl enable --now nginx

mkdir -p /var/www/html/site
cd /var/www/html/site
git clone GIT_FRONTEND_PLACEHOLDER . || true

if [ ! -f index.html ]; then
  echo "<h1>Frontend</h1><p>Sample</p>" > index.html
fi

cat > /etc/nginx/sites-available/default <<NGINX
server {
    listen 80 default_server;
    server_name _;
    root /var/www/html/site;
    index index.html;
    location / {
        try_files \$uri \$uri/ =404;
    }
    location /api/ {
        proxy_pass http://APP_PRIVATE_IP_PLACEHOLDER:3000/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
}
NGINX

systemctl restart nginx
WEBUD

# replace PLACEHOLDERS AND LAUNCH INSTANCES ---
sed -i "s|DBNAME_PLACEHOLDER|$DB_NAME|g" user-data-db.sh
sed -i "s|DBUSER_PLACEHOLDER|$DB_USER|g" user-data-db.sh
sed -i "s|DBPASS_PLACEHOLDER|$DB_PASS|g" user-data-db.sh

say "Launching DB instance..."
DB_JSON=$(aws ec2 run-instances --region "$REGION" --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" --security-group-ids "$DB_SG_ID" --user-data "file://user-data-db.sh" --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${TAG_PREFIX}-db}]" --query "Instances[0]" --output json)
DB_INSTANCE_ID=$(echo "$DB_JSON" | jq -r .InstanceId)
aws ec2 wait instance-running --region "$REGION" --instance-ids "$DB_INSTANCE_ID"
DB_PRIVATE_IP=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$DB_INSTANCE_ID" --query "Reservations[0].Instances[0].PrivateIpAddress" --output text)
say "DB Private IP: $DB_PRIVATE_IP"

# Patch app user-data
sed -i "s|GIT_BACKEND_PLACEHOLDER|$GIT_BACKEND|g" user-data-app.sh
sed -i "s|APP_VERSION_PLACEHOLDER|$APP_VERSION|g" user-data-app.sh
sed -i "s|DB_HOST_PLACEHOLDER|$DB_PRIVATE_IP|g" user-data-app.sh
sed -i "s|DBNAME_PLACEHOLDER|$DB_NAME|g" user-data-app.sh
sed -i "s|DBUSER_PLACEHOLDER|$DB_USER|g" user-data-app.sh
sed -i "s|DBPASS_PLACEHOLDER|$DB_PASS|g" user-data-app.sh

say "Launching App instance..."
APP_JSON=$(aws ec2 run-instances --region "$REGION" --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" --security-group-ids "$APP_SG_ID" --user-data "file://user-data-app.sh" --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${TAG_PREFIX}-app}]" --query "Instances[0]" --output json)
APP_INSTANCE_ID=$(echo "$APP_JSON" | jq -r .InstanceId)
aws ec2 wait instance-running --region "$REGION" --instance-ids "$APP_INSTANCE_ID"
APP_PRIVATE_IP=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$APP_INSTANCE_ID" --query "Reservations[0].Instances[0].PrivateIpAddress" --output text)
APP_PUBLIC_IP=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$APP_INSTANCE_ID" --query "Reservations[0].Instances[0].PublicIpAddress" --output text || echo "N/A")
say "App private: $APP_PRIVATE_IP public: $APP_PUBLIC_IP"

# Patch web user-data
sed -i "s|APP_PRIVATE_IP_PLACEHOLDER|$APP_PRIVATE_IP|g" user-data-web.sh
sed -i "s|GIT_FRONTEND_PLACEHOLDER|$GIT_FRONTEND|g" user-data-web.sh

say "Launching Web instance..."
WEB_JSON=$(aws ec2 run-instances --region "$REGION" --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" --key-name "$KEY_NAME" --security-group-ids "$WEB_SG_ID" --user-data "file://user-data-web.sh" --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${TAG_PREFIX}-web}]" --query "Instances[0]" --output json)
WEB_INSTANCE_ID=$(echo "$WEB_JSON" | jq -r .InstanceId)
aws ec2 wait instance-running --region "$REGION" --instance-ids "$WEB_INSTANCE_ID"
WEB_PUBLIC_IP=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$WEB_INSTANCE_ID" --query "Reservations[0].Instances[0].PublicIpAddress" --output text)

# Summary
cat <<OUT
Deployment complete!
Region: $REGION
Web URL: http://$WEB_PUBLIC_IP/
App (private): $APP_PRIVATE_IP
DB (private): $DB_PRIVATE_IP
KEY: ${KEY_NAME}.pem
Instances: DB=$DB_INSTANCE_ID APP=$APP_INSTANCE_ID WEB=$WEB_INSTANCE_ID
OUT

say "Done."
