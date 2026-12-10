variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-west-1"
}

variable "instance_type" {
  description = "Server size. t3.small (2 GB) is the least that runs k3s plus the app comfortably."
  type        = string
  default     = "t3.small"
}

variable "disk_gb" {
  description = "Disk size in GB: the system, the images, the database and the uploaded runs."
  type        = number
  default     = 30
}

variable "admin_cidr" {
  description = "The only address allowed to use SSH and the Kubernetes API: your own public IP, as x.x.x.x/32 (a /24 or narrower is accepted)."
  type        = string

  validation {
    # A valid IPv4 CIDR no wider than /24: "0.0.0.0/1" or "10.0.0.0/0" would
    # otherwise open SSH and the Kubernetes API to much of the internet.
    condition = (
      can(cidrhost(var.admin_cidr, 0)) &&
      can(regex("^[0-9.]+/[0-9]+$", var.admin_cidr)) &&
      try(tonumber(split("/", var.admin_cidr)[1]) >= 24, false)
    )
    error_message = "admin_cidr must be a valid IPv4 CIDR with a prefix of /24 or longer, ideally your own public IP as x.x.x.x/32. Wider ranges (such as 0.0.0.0/0 or 0.0.0.0/1) would open SSH and the Kubernetes API to much of the internet and are refused."
  }
}

variable "ssh_public_key" {
  description = "Your SSH public key (the contents of the .pub file). The private key never leaves your computer."
  type        = string
}

variable "k3s_version" {
  description = "The k3s release to install, exactly as on https://github.com/k3s-io/k3s/releases (for example v1.NN.N+k3s1). Pinned so two servers built from this file run the same Kubernetes; the install script checks the download against that release's checksums."
  type        = string

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+\\+k3s[0-9]+$", var.k3s_version))
    error_message = "k3s_version must be one exact release such as v1.NN.N+k3s1 (see https://github.com/k3s-io/k3s/releases), not a channel like \"stable\"."
  }
}
