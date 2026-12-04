let
  inherit (import ./secrets-keys.nix) kiss blade ene rook artemis nicho;

  # ===========================================
  # HOST KEYS live in secrets-keys.nix
  # ===========================================


  # ===========================================
  # HOST GROUPS - organize by access level
  # ===========================================
  desktops = [ kiss ];           # kiss only — blade does not hold the user identity
  servers = [ ene rook artemis ]; # server machines only
  streaming = [ rook ];          # stream bouncer

in
{
  # ===========================================
  # DESKTOP-ONLY SECRETS (kiss)
  # ===========================================
  "modules/core/config/secrets/id_ed25519.age".publicKeys = desktops ++ [ nicho ];
  "modules/core/config/secrets/ssh_config.age".publicKeys = desktops ++ [ nicho ];
  "modules/core/config/secrets/work_creds.age".publicKeys = [ kiss blade nicho ];
  "modules/core/config/secrets/user_password.age".publicKeys = desktops ++ [ nicho ];

  # ===========================================
  # SERVER SECRETS (ene)
  # ===========================================
  "modules/servers/secrets/xai_api_key.age".publicKeys = servers ++ [ nicho ];
  "modules/servers/secrets/hermes_env.age".publicKeys = [ ene nicho ];
  # Matrix (modules/servers/matrix.nix): one-line Tuwunel registration token,
  # and the mautrix-gmessages env file (pickle key + provisioning secret).
  "modules/servers/secrets/tuwunel_registration_token.age".publicKeys = [ ene nicho ];
  "modules/servers/secrets/mautrix_gmessages_env.age".publicKeys = [ ene nicho ];
  # mautrix-instagram env file (pickle key + provisioning secret).
  "modules/servers/secrets/mautrix_instagram_env.age".publicKeys = [ ene nicho ];
  # One line: raw session token for `hermes serve` (Hermes Desktop remote backend on ene).
  # Desktop (kiss) pastes the same value as the Remote gateway session token.
  # The file is only encrypted for ene + nicho today. Listing rook here makes
  # rook's agenix auto-map try (and fail) to decrypt it at activation, so add
  # rook back in the same commit that re-encrypts it (`agenix -r`).
  "modules/servers/secrets/hermes_ssh_config.age".publicKeys = [ ene nicho ];

  # ===========================================
  # ARTEMIS SECRETS (artemis VPS)
  # ===========================================
  "modules/servers/secrets/artemis_authorized_keys.age".publicKeys = [ artemis nicho ];
  "modules/servers/secrets/gemini_api_key.age".publicKeys = servers ++ [ nicho ];

  # ===========================================
  # STREAMING SECRETS (rook — stream bouncer)
  # ===========================================
  "modules/servers/secrets/twitch_stream_key.age".publicKeys = streaming ++ [ nicho ];
  "modules/servers/secrets/x_stream_key.age".publicKeys = streaming ++ [ nicho ];

  # ===========================================
  # ROOK HERMES SECRETS
  # ===========================================
  "modules/servers/secrets/rook_env.age".publicKeys = [ rook nicho ];
  # DeepSeek API key for the isolated intern-ds user (modules/servers/intern-ds.nix).
  "modules/servers/secrets/deepseek_api_key.age".publicKeys = [ rook nicho ];
  # Raw xAI API key, one line. Honcho deriver only. Not SuperGrok OAuth.
  # Create on kiss: agenix -e modules/servers/secrets/honcho_xai_api_key.age
  "modules/servers/secrets/honcho_xai_api_key.age".publicKeys = [ rook nicho ];

  # ===========================================
  # HOME ASSISTANT SECRETS (rook — Hermes + HA bridge)
  # ===========================================
  "modules/servers/secrets/ha_long_lived_token.age".publicKeys = [ rook nicho ];
  "modules/servers/secrets/ha_webhook_secret.age".publicKeys = [ rook nicho ];
  # Tapo C200 RTSP URL (one line) — create with: agenix -e modules/servers/secrets/tapo_c200_rtsp.age
  "modules/servers/secrets/tapo_c200_rtsp.age".publicKeys = [ rook nicho ];

  # ===========================================
  # MESH DB SECRETS (agent → Postgres on Rook)
  # ===========================================
  # Ene's read-only credentials (decrypted on ene)
  "modules/servers/secrets/ene_pg_finance_reader.age".publicKeys = [ ene nicho ];
  "modules/servers/secrets/ene_pg_personal_reader.age".publicKeys = [ ene nicho ];
  # Rook's Postgres role passwords (decrypted on rook, applied via activation script)
  "modules/servers/secrets/pg_mesh_password.age".publicKeys = [ rook nicho ];
  "modules/servers/secrets/pg_mesh_reader_password.age".publicKeys = [ rook nicho ];
  "modules/servers/secrets/pg_finance_admin_password.age".publicKeys = [ rook nicho ];
  "modules/servers/secrets/pg_personal_admin_password.age".publicKeys = [ rook nicho ];
  "modules/servers/secrets/pg_work_admin_password.age".publicKeys = [ rook nicho ];

  # Hermes Desktop remote backend session token (kiss → rook). Same value the
  # app already stores for rook, so no re-sign-in is needed.
  "modules/servers/secrets/hermes_desktop_token.age".publicKeys = [ rook nicho ];

  # ===========================================
  # BUILD SERVER (rook — Attic cache)
  # ===========================================
  # One line: ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64="<openssl genrsa -traditional 4096 | base64 -w0>"
  # Create on kiss: agenix -e modules/servers/secrets/attic_env.age
  "modules/servers/secrets/attic_env.age".publicKeys = [ rook nicho ];
  # One line: push+pull JWT from `atticd-atticadm make-token` on rook (see docs/rook-build-server.md)
  "modules/servers/secrets/attic_push_token.age".publicKeys = [ rook nicho ];

  # ===========================================
  # PROTON MAIL BRIDGE (rook — IMAP/SMTP password)
  # ===========================================
  # Per-device Bridge password printed by `sudo proton-bridge-cli` then `info`.
  # Create this file yourself on kiss, one line, no newline:
  #   agenix -e modules/servers/secrets/proton_bridge_password.age
  # Recipients should be rook + nicho. Do not commit a stub .age file.
  # Uncomment when the file exists:
  # "modules/servers/secrets/proton_bridge_password.age".publicKeys = [ rook nicho ];
}
