create table users (
  id uuid primary key,
  email text not null unique,
  pw_hash text not null,
  totp_secret bytea not null,
  totp_last_step bigint not null default 0,
  key_check text,
  epoch uuid not null,
  epoch_seq bigint not null default 0,
  last_seq bigint not null default 0,
  created_at timestamptz not null default now()
);

create table recovery_codes (
  user_id uuid not null references users on delete cascade,
  hash bytea not null,
  used_at timestamptz,
  primary key (user_id, hash)
);

create table sessions (
  family uuid primary key,
  user_id uuid not null references users on delete cascade,
  created_at timestamptz not null default now(),
  revoked_at timestamptz
);

create table refresh_tokens (
  hash bytea primary key,
  family uuid not null references sessions on delete cascade,
  parent bytea,
  issued_at timestamptz not null,
  used_at timestamptz,
  expires_at timestamptz not null
);

create index refresh_tokens_family on refresh_tokens (family);

create table access_tokens (
  hash bytea primary key,
  family uuid not null references sessions on delete cascade,
  refresh_hash bytea not null references refresh_tokens on delete cascade,
  expires_at timestamptz not null
);

create index access_tokens_refresh on access_tokens (refresh_hash);
