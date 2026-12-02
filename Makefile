.PHONY: check up-edge up-lab up-gcp up-aws

check:
	sh scripts/check.sh

up-edge:
	docker compose -f edge/docker-compose.yml up -d --build

up-lab:
	docker compose -f edge/docker-compose.yml -f edge/docker-compose.lab.yml up -d --build

up-gcp:
	docker compose -f cloud/gcp/docker-compose.yml up -d

up-aws:
	docker compose -f cloud/aws/docker-compose.yml up -d
