{pkgs}: {
  deps = [
    pkgs.minio-client
    pkgs.minio
    pkgs.redis
  ];
}
