create table if not exists passkeys (
  cred_id bytea primary key,
  user_id uuid not null references users on delete cascade,
  passkey jsonb not null,
  created_at timestamptz not null default now()
);
alter table sessions add column if not exists code_at timestamptz;
