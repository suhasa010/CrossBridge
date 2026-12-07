# Security and limitations

This experimental receiver is unauthenticated, unencrypted and runs with KOReader's privileges. Do not enable it on public or untrusted Wi-Fi. A LAN peer can consume storage or repeatedly connect. The limits (four active clients, 200 MiB per upload, 20-second inactivity timeout, 4096 entries per listing) are not a total disk quota or denial-of-service protection. A slow continuous sender may keep a connection alive. Local filesystem races and power loss are not fully addressed; hidden partial files may remain after abnormal termination. Do not put symlinks or sensitive files in the destination. Firewall cleanup is best effort and cannot run after a crash. There is no automatic discovery or HTTPS.

Report security problems privately to the repository maintainer; do not publish an exploit or personal network details in a public issue. Public release should follow device regression testing and further review.
