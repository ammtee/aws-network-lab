# AWS network lab

A small VPC I build and tear down with the AWS CLI to practise the networking parts of AWS: subnets, route tables, an internet gateway, security groups and a bastion host. There's also a least privilege IAM group for "someone who can only start and stop the lab machines".

## Layout

```
VPC 10.0.0.0/16
│
├── Public subnet 10.0.1.0/24 ── route table: 10.0.0.0/16 local, 0.0.0.0/0 -> internet gateway
│     └── lab-bastion (EC2)      SG: SSH 22 from my IP /32 only
│
└── Private subnet 10.0.2.0/24 ── route table: 10.0.0.0/16 local only
      └── lab-private (EC2)       SG: SSH and ICMP from the bastion SG only, no public IP
```

What makes a subnet "public" is only its route table. Both subnets look the same until the public one gets the `0.0.0.0/0 -> igw` route.

## Run it

You need AWS CLI v2 with credentials, and the lab costs a few cents an hour while the two `t3.micro` instances run (free tier covers 750 hours a month of one instance).

```bash
bash scripts/create-network.sh      # builds everything, prints the SSH commands
bash scripts/teardown.sh            # deletes everything tagged Project=network-lab
bash scripts/create-iam.sh          # optional: limited operator user
```

## Tests I run once it's up

| Test | Expected | Why |
|---|---|---|
| `ssh` to the bastion from my laptop | works | SG allows 22 from my IP |
| `ssh -J bastion private` | works | private SG allows 22 from the bastion SG |
| `ping 10.0.2.x` from the bastion | replies | ICMP allowed from the bastion SG |
| `curl https://aws.amazon.com` on the private instance | hangs | no route to the internet, no NAT |
| private instance has a public IP? | no | `--no-associate-public-ip-address` |

A timeout means a security group or route is dropping the traffic. "Connection refused" means the packet got there but nothing is listening. Knowing that difference tells you where to look first.

## IAM

`iam/lab-operator-policy.json` lets a user list EC2 and network resources, and start, stop or reboot an instance only if it's tagged `Project=network-lab`. Trying to stop any other instance gets `UnauthorizedOperation`. I test it by signing in as that user and trying both.

The instances also require IMDSv2 (`HttpTokens=required`), so nothing on them can read instance metadata without a session token.

## Things I'd add next

- A NAT gateway, to let the private instance install updates. It costs around 32 USD a month plus data, so for the lab I'd create it, test it and delete it the same day.
- VPC Flow Logs to CloudWatch, to see the rejected packets instead of guessing.
- Session Manager instead of a bastion, so port 22 doesn't need to be open at all.

## Status

- [x] Scripts and IAM policy written and checked with ShellCheck
- [x] Built and tested in my AWS account on 29 Dec 2026: 9 of 9 tests passed, output in [docs/test-run.txt](docs/test-run.txt)
- [x] Torn down afterwards with `teardown.sh`, so it isn't using any credits

`bash scripts/run-tests.sh` runs the checks above automatically against a running lab (SSH through the bastion, ping, the no-internet check, IMDSv2, and an IAM policy simulation for the lab-operator user).
