create table if not exists pairs (
  id uuid primary key,
  owner uuid not null unique references users on delete cascade,
  last_seq bigint not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists pair_members (
  token_hash bytea primary key,
  pair_id uuid not null references pairs on delete cascade,
  place smallint not null check (place in (1, 2)),
  unique (pair_id, place)
);

create table if not exists pair_invites (
  secret_hash bytea primary key,
  pair_id uuid not null unique references pairs on delete cascade,
  expires_at timestamptz not null
);

create table if not exists pair_records (
  pair_id uuid not null references pairs on delete cascade,
  id uuid not null,
  version bigint not null,
  seq bigint not null,
  deleted boolean not null,
  sealed bytea not null,
  primary key (pair_id, id)
);

create index if not exists pair_records_pull on pair_records (pair_id, seq);
