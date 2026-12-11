terraform {
  required_version = ">= 1.3"
  required_providers {
    # percona/chaos is distributed privately: install it into the local plugin
    # directory (~/.terraform.d/plugins/registry.terraform.io/percona/chaos/...)
    # before `terraform init`. See doc/chaos.md.
    chaos = {
      source  = "percona/chaos"
      version = "~> 1.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.4"
    }
  }
}
