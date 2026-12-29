# The image in which attack-box.sh runs the attack scripts. Any change of this file makes a new version.
FROM alpine:3.22
RUN apk add --no-cache bash curl nodejs postgresql-client python3
