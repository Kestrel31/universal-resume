terraform {
  required_version = ">= 1.3"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

provider "aws" {
  region = "ap-southeast-2"
}

# ---------- Inputs (fill in from your existing resources) ----------
variable "subnet_id" {
  description = "Public subnet ID. Leave null to use the default VPC."
  type        = string
  default     = null
}

variable "security_group_ids" {
  description = "Existing SG IDs (must allow inbound 80/443). Leave empty to create one."
  type        = list(string)
  default     = []
}

variable "key_name" {
  description = "Existing EC2 key pair name (optional; null = no SSH key)."
  type        = string
  default     = null
}

variable "instance_profile_name" {
  description = "Existing IAM instance profile used by the old instance. If null, one is created."
  type        = string
  default     = null
}

# ---------- Lookups ----------
variable "ami_name" {
  description = "AMI name to use. Set to \"al2023-ami-2023.*-kernel-6.*-x86_64\" to float to the newest."
  type        = string
  default     = "al2023-ami-2023.12.20260909.0-kernel-6.18-x86_64"
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = [var.ami_name]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnet" "selected" {
  count = var.subnet_id == null ? 0 : 1
  id    = var.subnet_id
}

locals {
  vpc_id = var.subnet_id == null ? data.aws_vpc.default.id : data.aws_subnet.selected[0].vpc_id
  tags = {
    Name    = "resume-webserver"
    role    = "webserver2" # CodeDeploy deployment group most likely matches on this tag
    project = "resume"
  }
}

# ---------- Security group (only if none supplied) ----------
resource "aws_security_group" "web" {
  count       = length(var.security_group_ids) == 0 ? 1 : 0
  name_prefix = "resume-web-"
  description = "HTTP/HTTPS for resume site"
  vpc_id      = local.vpc_id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = local.tags
}

# ---------- IAM (only if no instance profile supplied) ----------
resource "aws_iam_role" "ec2" {
  count = var.instance_profile_name == null ? 1 : 0
  name_prefix = "resume-ec2-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

# CodeDeploy agent downloads its installer and reads bundles from S3
resource "aws_iam_role_policy_attachment" "s3_read" {
  count      = var.instance_profile_name == null ? 1 : 0
  role       = aws_iam_role.ec2[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
}

resource "aws_iam_role_policy_attachment" "ssm" {
  count      = var.instance_profile_name == null ? 1 : 0
  role       = aws_iam_role.ec2[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2" {
  count       = var.instance_profile_name == null ? 1 : 0
  name_prefix = "resume-ec2-"
  role        = aws_iam_role.ec2[0].name
}

# ---------- EC2 ----------
resource "aws_instance" "web" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t2.micro"
  subnet_id              = var.subnet_id
  vpc_security_group_ids = length(var.security_group_ids) == 0 ? [aws_security_group.web[0].id] : var.security_group_ids
  key_name               = var.key_name
  iam_instance_profile   = var.instance_profile_name != null ? var.instance_profile_name : aws_iam_instance_profile.ec2[0].name

  metadata_options {
    http_tokens = "required" # IMDSv2
  }

  user_data = <<-EOF
    #!/bin/bash
    set -e
    dnf install -y nginx ruby wget
    systemctl enable --now nginx

    # CodeDeploy agent (region-specific installer)
    cd /tmp
    wget https://aws-codedeploy-ap-southeast-2.s3.ap-southeast-2.amazonaws.com/latest/install
    chmod +x install
    ./install auto
    systemctl enable --now codedeploy-agent
  EOF

  tags        = local.tags
  volume_tags = local.tags
}

resource "aws_eip" "web" {
  instance = aws_instance.web.id
  domain   = "vpc"
  tags     = local.tags
}

output "public_ip" {
  value = aws_eip.web.public_ip
}

output "instance_id" {
  value = aws_instance.web.id
}
