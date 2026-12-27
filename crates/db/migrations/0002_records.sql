create table records (
  user_id uuid not null references users on delete cascade,
  id uuid not null,
  tbl text not null,
  version bigint not null,
  seq bigint not null,
  deleted boolean not null,
  sealed bytea not null,
  primary key (user_id, id)
);

create index records_pull on records (user_id, seq);

create table records_retired (
  user_id uuid not null references users on delete cascade,
  id uuid not null,
  tbl text not null,
  version bigint not null,
  seq bigint not null,
  deleted boolean not null,
  sealed bytea not null,
  key_check text,
  retired_at timestamptz not null,
  primary key (user_id, retired_at, id)
);
