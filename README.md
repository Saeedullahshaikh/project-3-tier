# AWS 3-Tier Architecture

Automated deployment of Web → App → Database architecture on AWS.


## Architecture

- **Web Tier**: Nginx (public)
- **App Tier**: Node.js (private)
- **Database Tier**: MariaDB (private)

## Features

- **One-Command Deployment** - Deploy entire infrastructure with single script
- **Auto Security Configuration** - Security groups automatically configured
- **IP Auto-Detection** - SSH access restricted to your IP
- **Custom Applications** - Deploy your own frontend/backend
- **Easy Cleanup** - Destroy all resources with one command
- **Cost-Effective** - Uses t2.micro (free tier eligible)

- ## Requirements

- AWS CLI configured
- `jq` and `curl` installed
- AWS credentials


## Usage

### Deploy Infrastructure

```bash
# Clone repository
git clone https://github.com/Saeedullahshaikh/project-3-tier.git
cd project-3-tier

# Run deployment
./deploy.sh
```

Output:
```
Deployment complete!
Web URL: http://<WEB_PUBLIC_IP>/
```

### Access Application

```bash
# View web application
curl http://<WEB_PUBLIC_IP>/

# Test API endpoint
curl http://<WEB_PUBLIC_IP>/api/health

# SSH to web server
ssh -i three-tier-demo-key.pem ubuntu@<WEB_PUBLIC_IP>
```

### Destroy Infrastructure

```bash
# Clean up all resources
./destroy.sh
```

**What destroy.sh does:**
- Terminates all EC2 instances (web, app, db)
- Deletes security groups
- Waits for complete resource cleanup
- Prevents unnecessary AWS charges

**Important:** Always run destroy.sh when done to avoid charges!

## Configuration

Edit `deploy.sh` to customize:

```bash
REGION="ap-south-1"                    # AWS region
INSTANCE_TYPE="t2.micro"               # Instance type
GIT_BACKEND="<your-backend-repo>"      # Backend repo
GIT_FRONTEND="<your-frontend-repo>"    # Frontend repo
DB_NAME="appdb"                        # Database name
DB_USER="appuser"                      # DB username
DB_PASS="apppass123"                   # DB password
```

### Use Your Own Apps

```bash
export GIT_BACKEND="https://github.com/yourusername/backend.git"
export GIT_FRONTEND="https://github.com/yourusername/frontend.git"
./deploy.sh
```

## What Gets Deployed

- **3 EC2 Instances** (Ubuntu 22.04)
- **3 Security Groups** (Web, App, DB)
- **SSH Key Pair**
- **Auto-configured Services**

## Security

- SSH restricted to your IP (auto-detected)
- Database only accessible from app tier
- App tier only accessible from web tier


## Author

Saeedullah Shaikh - [@Saeedullahshaikh](https://github.com/Saeedullahshaikh)
