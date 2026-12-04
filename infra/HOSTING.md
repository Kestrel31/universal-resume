# Hosting the resume site: options and costs

Site: static files in `docs/`, CSS built with `npm run build`.
Current host: GitHub Pages at `git.webfranzresume.click` (free).
DNS: Cloudflare. Registrar: AWS.

## Option comparison

| Option | Approx. cost | Notes |
|---|---|---|
| GitHub Pages (current) | $0 | Build runs in GitHub Actions. Recommended. |
| S3 + CloudFront | cents/month | Cheapest AWS option. No server, no public IPv4 charge. |
| Lightsail instance | ~$5/month | Static IP included free. Simple, but still a server. |
| EC2 t2.micro + Elastic IP (`infra/terraform/main.tf`) | ~$3.65/month for the IPv4 address, plus instance cost after the free tier | Full control, most upkeep. |

AWS bills any public IPv4 address (about $0.005/hour), whether Elastic or auto-assigned. Verify current rates on the AWS pricing page.
The EC2 free tier covers 750 hours of public IPv4 for the first 12 months only.

## Cheaper AWS solution: S3 + CloudFront (no server)

1. Build locally or in CI: `npm ci && npm run build`.
2. Create a private S3 bucket (e.g. `webfranzresume-site`) in `ap-southeast-2`.
3. Upload: `aws s3 sync docs/ s3://webfranzresume-site --delete`
4. Create a CloudFront distribution:
   - Origin: the bucket, with Origin Access Control (keeps the bucket private).
   - Default root object: `index.html`.
   - Viewer protocol: redirect HTTP to HTTPS.
5. Certificate: request a free ACM certificate in **us-east-1** for `git.webfranzresume.click`.
   Validate it with the CNAME record ACM gives you, added in Cloudflare.
6. Cloudflare DNS: CNAME `git` -> `dxxxxxxxx.cloudfront.net`, **DNS only**.
7. Deploy updates: `aws s3 sync docs/ s3://webfranzresume-site --delete`, then
   `aws cloudfront create-invalidation --distribution-id <ID> --paths "/*"`.

Expected cost for a resume page: well under $1/month (CloudFront and S3 free tiers usually cover it).

## Why not a Cloudflare Tunnel on EC2?

A tunnel removes the need for inbound ports and a stable IP, but the instance still needs outbound internet.
In a private subnet that means a NAT gateway (~$30+/month), which costs more than the IP it saves.
A tunnel only helps if the instance keeps an auto-assigned public IP, which is billed the same as an Elastic IP.

## Rehosting on EC2 (using main.tf)

1. `terraform init && terraform apply`
2. `terraform output public_ip`
3. Cloudflare: replace the `git` CNAME with an A record to that IP (DNS only first).
4. GitHub: Settings -> Pages -> clear the custom domain.
5. Re-enable the pipeline transition and release a change.
6. HTTPS: Cloudflare proxy (SSL mode Flexible), or `certbot --nginx -d git.webfranzresume.click`.
7. When done: `terraform destroy` removes the instance, EIP, and anything else Terraform created.

## Key pairs

A key pair has two parts: AWS stores the public key; **only you hold the private key (.pem)**. AWS cannot give it back.
Key pairs cost nothing, so keeping one is fine.

Choose one:

1. **No key (recommended).** Leave `key_name = null`. `infra/terraform/main.tf` already attaches
   `AmazonSSMManagedInstanceCore`, so you can connect without SSH:
   - Console: EC2 -> Instance -> Connect -> Session Manager
   - CLI: `aws ssm start-session --target <instance-id> --region ap-southeast-2`
   No open port 22 and no key to lose.

2. **Reuse the existing key.** If you still have the old `.pem`, set `key_name = "<existing-key-name>"`
   in `terraform.tfvars`. Find the name under EC2 -> Key Pairs.
   If the `.pem` is lost, the key is useless: delete it and make a new one.

3. **Create a new key with Terraform.** Add to `infra/terraform/main.tf`:
   ```hcl
   resource "tls_private_key" "web" {
     algorithm = "ED25519"
   }

   resource "aws_key_pair" "web" {
     key_name   = "resume-webserver"
     public_key = tls_private_key.web.public_key_openssh
   }

   resource "local_sensitive_file" "pem" {
     content         = tls_private_key.web.private_key_openssh
     filename        = "${path.module}/resume-webserver.pem"
     file_permission = "0400"
   }
   ```
   Then set `key_name = aws_key_pair.web.key_name` on the instance. Add `*.pem` and `terraform.tfstate*` to
   `.gitignore`: the private key is also stored in Terraform state.

4. **Create a key in the console.** EC2 -> Key Pairs -> Create. Download the `.pem` once, then
   `chmod 400 file.pem` and connect with `ssh -i file.pem ec2-user@<ip>`.

Never commit `.pem` files. If a key is exposed, delete the key pair and replace it. Note that deleting a key pair in AWS does not
remove its public key from already-running instances.
