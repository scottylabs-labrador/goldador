# Parent group for all teams
resource "keycloak_group" "teams" {
  realm_id = keycloak_realm.labrador.id
  name     = "teams"
}

# Team groups
locals {
  # Leadership group is created in the `leadership.tf` file.
  team_slugs = setsubtract(toset(keys(var.teams)), toset(["leadership"]))
}

resource "keycloak_group" "team_groups" {
  for_each  = local.team_slugs
  realm_id  = keycloak_realm.labrador.id
  parent_id = keycloak_group.teams.id
  name      = each.key
}

resource "keycloak_group" "team_admins_groups" {
  for_each  = local.team_slugs
  realm_id  = keycloak_realm.labrador.id
  parent_id = keycloak_group.team_groups[each.key].id
  name      = "${each.key}-${var.admin_group_suffix}"
}

# Team memberships
resource "keycloak_group_memberships" "team_memberships" {
  for_each = local.team_slugs
  realm_id = keycloak_realm.labrador.id
  group_id = keycloak_group.team_groups[each.key].id
  members  = var.teams[each.key].members.andrew_ids
}

resource "keycloak_group_memberships" "team_admins_memberships" {
  for_each = local.team_slugs
  realm_id = keycloak_realm.labrador.id
  group_id = keycloak_group.team_admins_groups[each.key].id
  members  = var.teams[each.key].admins.andrew_ids
}

# Team OIDC clients
locals {
  # Generate local clients
  local_clients = { for slug in local.team_slugs : "${slug}-local" => {
    client_id = "${slug}-local"
    root_url  = "http://localhost:3000"
    redirects = concat(
      [
        "http://localhost/api/auth/oauth2/callback/keycloak",
        "http://localhost/api/auth/callback/keycloak",
      ],
      flatten([
        for d in var.teams[slug].local_redirects : [
          "${d}/api/auth/callback/keycloak",
          "${d}/api/auth/oauth2/callback/keycloak",
        ]
      ])
    )
    web_origins = concat(
      ["http://localhost"],
      var.teams[slug].local_redirects
    )
  } if var.teams[slug].create_oidc_clients }

  # Generate development clients
  dev_clients = { for k, v in var.teams : "${k}-dev" => {
    client_id   = "${k}-dev"
    root_url    = v.website != "" ? "https://dev.${v.website}" : ""
    redirects   = ["https://dev.${v.server}/api/auth/oauth2/callback/keycloak", "https://dev.${v.server}/api/auth/callback/keycloak"]
    web_origins = ["https://dev.${v.server}"]
  } if v.create_oidc_clients && v.server != "" }

  # Generate staging clients
  staging_clients = { for k, v in var.teams : "${k}-staging" => {
    client_id = "${k}-staging"
    root_url  = v.website != "" ? "https://staging.${v.website}" : ""
    # Recruit serves its UI and API through one Railway staging origin.
    redirects = concat(
      ["https://staging.${v.server}/api/auth/oauth2/callback/keycloak", "https://staging.${v.server}/api/auth/callback/keycloak"],
      k == "labrador-recruit" ? ["https://recruit-web-v2-recruit-v2-staging.up.railway.app/api/auth/oauth2/callback/keycloak"] : [],
    )
    web_origins = ["https://staging.${v.server}"]
  } if v.create_oidc_clients && v.server != "" }

  # Generate prod clients
  prod_clients = { for k, v in var.teams : "${k}-prod" => {
    client_id   = "${k}-prod"
    root_url    = v.website != "" ? "https://${v.website}" : ""
    redirects   = ["https://${v.server}/api/auth/oauth2/callback/keycloak", "https://${v.server}/api/auth/callback/keycloak"]
    web_origins = ["https://${v.server}"]
  } if v.create_oidc_clients && v.server != "" }

  # Merge them into one map
  all_clients = merge(local.local_clients, local.dev_clients, local.staging_clients, local.prod_clients)
}

resource "keycloak_openid_client" "team_oidc_clients" {
  for_each  = local.all_clients
  realm_id  = keycloak_realm.labrador.id
  client_id = each.value.client_id

  access_type = "CONFIDENTIAL"

  # Access settings
  root_url            = each.value.root_url
  valid_redirect_uris = each.value.redirects
  web_origins         = each.value.web_origins

  # Capability config
  standard_flow_enabled    = true
  service_accounts_enabled = true

  # Logout settings
  frontchannel_logout_enabled = true
}

# Include a `groups` claim in the token that includes the groups the user is a member of
resource "keycloak_openid_group_membership_protocol_mapper" "group_membership_mapper" {
  realm_id                   = keycloak_realm.labrador.id
  for_each                   = keycloak_openid_client.team_oidc_clients
  client_id                  = each.value.id
  name                       = "group-membership-mapper"
  claim_name                 = "groups"
  full_path                  = false
  add_to_token_introspection = true
}

# Include the current client in the token's `aud` audience claim
resource "keycloak_openid_audience_protocol_mapper" "audience_mapper" {
  realm_id                 = keycloak_realm.labrador.id
  for_each                 = keycloak_openid_client.team_oidc_clients
  client_id                = each.value.id
  name                     = "audience-mapper"
  included_client_audience = each.value.client_id
}

# Include the `full_email` claim in the token
resource "keycloak_openid_user_attribute_protocol_mapper" "full_email_mapper" {
  realm_id       = keycloak_realm.labrador.id
  for_each       = keycloak_openid_client.team_oidc_clients
  client_id      = each.value.id
  name           = "full-email-mapper"
  user_attribute = "fullEmail"
  claim_name     = "full_email"
}
