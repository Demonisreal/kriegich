#![cfg(feature = "pg")]

mod common;

use std::collections::HashMap;
use std::process::Command;
use std::time::Duration;

use api::admin;
use api_types::*;
use common::*;
use db::records::{self, Incoming};
use sqlx::{ConnectOptions, PgPool};
use tokio::time::timeout;
use uuid::Uuid;

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn what_one_device_pushes_the_other_pulls(pool: PgPool) {
    let w = World::new(pool).await;
    let (phone, emulator) = (w.device().await, w.device().await);
    let ids: Vec<Uuid> = (0..5).map(|_| Uuid::now_v7()).collect();
    let results = phone.push(ids.iter().map(|id| change(*id, "AQID")).collect()).await;
    assert!(results.iter().all(|r| r.status == PushStatus::Ok && r.version == Some(1)));

    let first: PullResp = ok(emulator.try_pull(0, 3).await);
    assert_eq!((first.cursor, first.more, first.records.len()), (3, true, 3));
    let rest: PullResp = ok(emulator.try_pull(first.cursor, 3).await);
    assert_eq!((rest.cursor, rest.more, rest.records.len()), (5, false, 2));
    let pulled: Vec<String> = first.records.iter().chain(&rest.records).map(|r| r.id.clone()).collect();
    assert_eq!(pulled, ids.iter().map(Uuid::to_string).collect::<Vec<_>>());
    assert_eq!(first.records[0].sealed, "AQID");

    let nothing_new = emulator.pull(5).await;
    assert_eq!((nothing_new.cursor, nothing_new.more, nothing_new.records.len()), (5, false, 0));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn last_writer_wins_and_moves_to_the_end(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let (a, b) = (Uuid::now_v7(), Uuid::now_v7());
    device.push(vec![change(a, "AQID"), change(b, "AQID")]).await;
    let again = device.push(vec![change(a, "BAUG")]).await;
    assert_eq!(again[0].version, Some(2));

    let pulled = device.pull(0).await.records;
    let seen: Vec<_> = pulled.iter().map(|r| (r.id.as_str(), r.version, r.seq, r.sealed.as_str())).collect();
    assert_eq!(seen, [(b.to_string().as_str(), 1, 2, "AQID"), (a.to_string().as_str(), 2, 3, "BAUG")]);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn accounts_never_see_or_change_each_other(pool: PgPool) {
    let w = World::new(pool).await;
    let (mine, theirs) = (w.device().await, w.stranger().await);
    let id = Uuid::now_v7();
    mine.push(vec![change(id, "AQID")]).await;
    let pushed = theirs.push(vec![Change { deleted: true, base: 9, ..change(id, "BAUG") }]).await;
    assert_eq!(pushed[0].version, Some(1));

    let (own, other) = (mine.pull(0).await.records, theirs.pull(0).await.records);
    assert_eq!((own.len(), own[0].sealed.as_str(), own[0].deleted, own[0].version), (1, "AQID", false, 1));
    assert_eq!((other.len(), other[0].sealed.as_str(), other[0].deleted), (1, "BAUG", true));

    let crossed = Device { world: &w, access: theirs.access.clone(), epoch: mine.epoch.clone(), ..theirs };
    assert_eq!(code(crossed.try_pull(0, 10).await), error(409, "resync"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn reader_misses_nothing_while_two_devices_write(pool: PgPool) {
    let w = World::new(pool).await;
    let (a, b, reader) = (w.device().await, w.device().await, w.device().await);
    let shared: Vec<Uuid> = (0..30).map(|_| Uuid::now_v7()).collect();
    let write = async |device: &Device<'_>, shift: usize| {
        for round in 0..20 {
            let batch = (0..10).map(|i| change(shared[(round * 7 + i * 3 + shift) % 30], "AQID")).collect();
            assert!(device.push(batch).await.iter().all(|r| r.status == PushStatus::Ok));
        }
    };
    let mut latest: HashMap<String, u64> = HashMap::new();
    let mut cursor = 0;
    let mut read = async || {
        let page: PullResp = ok(reader.try_pull(cursor, 25).await);
        for r in &page.records {
            assert!(r.seq > cursor);
            cursor = r.seq;
            latest.insert(r.id.clone(), r.version);
        }
        assert_eq!(page.cursor, cursor);
        cursor
    };

    let mut writers = std::pin::pin!(async { tokio::join!(write(&a, 0), write(&b, 1)) });
    loop {
        tokio::select! {
            biased;
            _ = &mut writers => break,
            _ = read() => {}
        }
    }
    while read().await < 400 {}

    let stored: Vec<(Uuid, i64)> = sqlx::query_as("select id, version from records").fetch_all(&w.pool).await.unwrap();
    assert_eq!(stored.iter().map(|(_, version)| version).sum::<i64>(), 400);
    let stored: HashMap<String, u64> = stored.into_iter().map(|(id, v)| (id.to_string(), v as u64)).collect();
    assert_eq!(latest, stored);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn second_writer_waits_for_the_first(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let (first, second) = (Uuid::now_v7(), Uuid::now_v7());
    let user: Uuid = sqlx::query_scalar("select id from users").fetch_one(&w.pool).await.unwrap();

    let mut tx = w.pool.begin().await.unwrap();
    let account = records::lock_account(&mut tx, user).await.unwrap();
    let slow = Incoming { id: first, tbl: TBL.into(), base: 0, keyed: false, deleted: false, sealed: vec![1] };
    records::put(&mut tx, user, account.last_seq + 1, &slow).await.unwrap();

    let mut waiting = std::pin::pin!(device.push(vec![change(second, "AQID")]));
    assert!(timeout(Duration::from_millis(300), &mut waiting).await.is_err());
    assert!(device.pull(0).await.records.is_empty());

    records::set_last_seq(&mut tx, user, account.last_seq + 1).await.unwrap();
    tx.commit().await.unwrap();
    waiting.await;
    let order: Vec<_> = device.pull(0).await.records.into_iter().map(|r| (r.id, r.seq)).collect();
    assert_eq!(order, [(first.to_string(), 1), (second.to_string(), 2)]);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_waiting_push_does_not_survive_a_password_reset(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let mut tx = w.pool.begin().await.unwrap();
    let user = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();

    let mut late = std::pin::pin!(device.try_push(vec![change(Uuid::now_v7(), "AQID")]));
    assert!(timeout(Duration::from_millis(300), &mut late).await.is_err());
    db::auth::revoke_all(&mut tx, user.id, w.now()).await.unwrap();
    tx.commit().await.unwrap();

    assert_eq!(code(late.await), error(401, "unauthorized"));
    assert_eq!(w.count("records").await, 0);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn pages_end_at_1000_records_or_4_mib(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let push = async |times: usize, n: usize, sealed: &str| {
        for _ in 0..times {
            device.push((0..n).map(|_| change(Uuid::now_v7(), sealed)).collect()).await;
        }
    };
    let pull = async |cursor: u64| {
        let page: PullResp = ok(device.try_pull(cursor, 5000).await);
        (page.records.len(), page.cursor, page.more)
    };
    push(5, 200, "AQID").await;
    assert_eq!(pull(0).await, (1000, 1000, false));
    push(1, 1, "AQID").await;
    assert_eq!(pull(0).await, (1000, 1000, true));
    assert_eq!(pull(1000).await, (1, 1001, false));

    push(4, 20, &"AAAA".repeat(21_000)).await;
    assert_eq!(pull(1001).await, (67, 1068, true));
    assert_eq!(pull(1068).await, (13, 1081, false));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn deletion_beats_an_older_change(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let id = Uuid::now_v7();
    device.push(vec![change(id, "AQID")]).await;
    device.push(vec![Change { base: 1, deleted: true, ..change(id, "BAUG") }]).await;

    let late = device.push(vec![Change { base: 1, ..change(id, "BwgJ") }, change(Uuid::now_v7(), "AQID")]).await;
    assert_eq!((late[0].status, late[0].reason, late[0].version), (PushStatus::Rejected, Some(Reason::Deleted), None));
    let current = late[0].current.as_ref().unwrap();
    assert_eq!((current.version, current.seq, current.deleted, current.sealed.as_str()), (2, 2, true, "BAUG"));
    assert_eq!(late[1].status, PushStatus::Ok);
    assert_eq!(device.pull(2).await.records[0].seq, 3);

    let deleted_twice = device.push(vec![Change { base: 0, deleted: true, ..change(id, "BAUG") }]).await;
    assert_eq!(deleted_twice[0].version, Some(3));
    let known = device.push(vec![Change { base: 3, ..change(id, "BwgJ") }]).await;
    assert_eq!((known[0].status, known[0].version), (PushStatus::Ok, Some(4)));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn keyed_rows_come_back_to_life(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let keyed = Change { keyed: true, ..change(Uuid::now_v7(), "AQID") };
    device.push(vec![keyed.clone(), Change { deleted: true, ..keyed.clone() }]).await;
    let revived = device.push(vec![keyed]).await;
    assert_eq!((revived[0].status, revived[0].version), (PushStatus::Ok, Some(3)));
    assert!(!device.pull(0).await.records[0].deleted);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_bad_change_does_not_stop_the_others(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let bad = Change { tbl: "tasks".into(), ..change(Uuid::now_v7(), "AQID") };
    let results = device.push(vec![bad.clone(), change(Uuid::now_v7(), "AQID")]).await;
    assert_eq!((results[0].id.as_str(), results[0].reason), (bad.id.as_str(), Some(Reason::Invalid)));
    assert_eq!(results[1].status, PushStatus::Ok);
    assert_eq!(device.pull(0).await.records.len(), 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn push_has_limits(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let many = |n: usize, sealed: &str| (0..n).map(|_| change(Uuid::now_v7(), sealed)).collect::<Vec<_>>();
    assert_eq!(code(device.try_push(many(201, "AQID")).await), error(413, "too_large"));
    assert_eq!(code(device.try_push(many(25, &"AAAA".repeat(21_000))).await), error(413, "too_large"));
    assert_eq!(w.count("records").await, 0);
    assert_eq!(device.push(many(200, "AQID")).await.len(), 200);
    assert_eq!(device.push(many(20, &"AAAA".repeat(21_000))).await.len(), 20);
}

async fn fill(w: &World, records: i32, bytes: i32) -> Uuid {
    sqlx::query(
        "insert into records (user_id, id, tbl, version, seq, deleted, sealed)
         select u.id, gen_random_uuid(), $1, 1, n, false, decode(repeat('00', $3), 'hex')
         from users u, generate_series(1, $2) n",
    )
    .bind(TBL)
    .bind(records)
    .bind(bytes)
    .execute(&w.pool)
    .await
    .unwrap();
    sqlx::query("update users set last_seq = $1").bind(i64::from(records)).execute(&w.pool).await.unwrap();
    sqlx::query_scalar("select id from records where seq = 1").fetch_one(&w.pool).await.unwrap()
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_full_account_still_replaces_what_it_has(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    let old = fill(&w, 499_999, 3).await;
    let (last, over) = (Uuid::now_v7(), Uuid::now_v7());
    let sent = vec![change(last, "AQID"), change(over, "AQID"), change(old, "BAUG"), change(old, "AQIDBA==")];
    let results = device.push(sent).await;
    let seen: Vec<_> = results.iter().map(|r| (r.status, r.reason)).collect();
    let (taken, refused) = ((PushStatus::Ok, None), (PushStatus::Rejected, Some(Reason::Invalid)));
    assert_eq!(seen, [taken, refused, taken, refused]);
    assert_eq!(w.count("records").await, 500_000);
    let gone = device.push(vec![Change { deleted: true, ..change(old, "BAUG") }]).await;
    assert_eq!(gone[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_account_holds_512_mib(pool: PgPool) {
    let w = World::new(pool).await;
    let device = w.device().await;
    fill(&w, 8191, 64 << 10).await;
    let half = "AAAA".repeat(10_922);
    let results = device.push((0..3).map(|_| change(Uuid::now_v7(), &half)).collect()).await;
    let seen: Vec<_> = results.iter().map(|r| r.status).collect();
    assert_eq!(seen, [PushStatus::Ok, PushStatus::Ok, PushStatus::Rejected]);
    assert_eq!(code(w.stranger().await.try_push(vec![change(Uuid::now_v7(), &half)]).await).0, 200);

    let smaller = Change { id: results[0].id.clone(), ..change(Uuid::now_v7(), "AQID") };
    let swapped = device.push(vec![smaller, change(Uuid::now_v7(), &half), change(Uuid::now_v7(), &half)]).await;
    assert_eq!(swapped.iter().map(|r| r.status).collect::<Vec<_>>(), seen);

    admin::reset_keys(&w.server, &mut w.answers(&[EMAIL]), EMAIL).await.unwrap();
    assert_eq!(w.device().await.push(vec![change(Uuid::now_v7(), &half)]).await[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn key_check_must_match(pool: PgPool) {
    let w = World::new(pool).await;
    let session = w.login().await;
    let unset =
        Device { world: &w, access: session.tokens.access_token, epoch: session.epoch, key_check: KEY_CHECK.into() };
    let mismatch = error(409, "key_mismatch");
    assert_eq!(code(unset.try_pull(0, 10).await), mismatch);
    assert_eq!(code(unset.try_push(vec![change(Uuid::now_v7(), "AQID")]).await), mismatch);

    let device = w.device().await;
    let other_key = Device { key_check: KEY_CHECK.replace('B', "C"), access: device.access.clone(), ..unset };
    assert_eq!(code(other_key.try_pull(0, 10).await), mismatch);
    assert_eq!(code(other_key.try_push(vec![change(Uuid::now_v7(), "AQID")]).await), mismatch);
    assert_eq!(w.count("records").await, 0);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn new_epoch_forces_a_full_sync(pool: PgPool) {
    let w = World::new(pool).await;
    let old = w.device().await;
    old.push(vec![change(Uuid::now_v7(), "AQID"), change(Uuid::now_v7(), "AQID")]).await;
    let before = old.pull(0).await;
    assert_eq!(before.epoch_seq, 0);
    assert_eq!(code(old.try_pull(3, 10).await), error(409, "resync"));
    assert_eq!(code(old.try_pull(u64::MAX, 10).await), error(409, "resync"));

    let mut ask = w.answers(&[]);
    admin::new_epoch(&w.server, &mut ask, EMAIL).await.unwrap();
    assert!(ask.said[1].contains("schon benutzte Ersatzcodes"));
    assert_eq!(code(old.try_pull(0, 10).await), error(401, "unauthorized"));
    let new = w.device().await;
    let stale = Device { world: &w, access: new.access.clone(), epoch: old.epoch, key_check: old.key_check };
    assert_eq!(code(stale.try_pull(0, 10).await), error(409, "resync"));
    assert_eq!(code(stale.try_push(vec![change(Uuid::now_v7(), "AQID")]).await), error(409, "resync"));

    let after = new.pull(0).await;
    assert_eq!((after.epoch_seq, &after.records), (2, &before.records));
}

#[sqlx::test(migrations = false)]
async fn new_epoch_works_on_an_old_dump(pool: PgPool) {
    db::MIGRATOR.run_to(6, &pool).await.unwrap();
    sqlx::raw_sql(
        "insert into users (id, email, pw_hash, totp_secret, epoch, last_seq)
         values (gen_random_uuid(), 'test@example.org', '', '', gen_random_uuid(), 7);
         insert into records select id, gen_random_uuid(), 'tbl', 1, 7, false, 'x' from users;
         insert into sessions (family, user_id) select gen_random_uuid(), id from users",
    )
    .execute(&pool)
    .await
    .unwrap();
    let ran = Command::new(env!("CARGO_BIN_EXE_schritt-server"))
        .args(["new-epoch", EMAIL])
        .env("DATABASE_URL", pool.connect_options().to_url_lossy().as_str())
        .env("SCHRITT_SECRET_KEY", "07".repeat(32))
        .output()
        .unwrap();
    assert!(ran.status.success(), "{}", String::from_utf8_lossy(&ran.stderr));
    let after: (i64, i64, bool) = sqlx::query_as(
        "select epoch_seq, (select count(*) from records), (select bool_and(revoked_at is not null) from sessions)
         from users",
    )
    .fetch_one(&pool)
    .await
    .unwrap();
    assert_eq!(after, (7, 1, true));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn reset_keys_moves_everything_aside(pool: PgPool) {
    let w = World::new(pool).await;
    let old = w.device().await;
    old.push((0..3).map(|_| change(Uuid::now_v7(), "AQID")).collect()).await;

    let wrong = admin::reset_keys(&w.server, &mut w.answers(&["vertippt@example.org"]), EMAIL).await;
    assert!(wrong.is_err());
    assert_eq!((w.count("records").await, w.count("records_retired").await), (3, 0));

    admin::reset_keys(&w.server, &mut w.answers(&[EMAIL]), EMAIL).await.unwrap();
    assert_eq!((w.count("records").await, w.count("records_retired").await), (0, 3));
    let kept: Vec<Option<String>> =
        sqlx::query_scalar("select distinct key_check from records_retired").fetch_all(&w.pool).await.unwrap();
    assert_eq!(kept, [Some(KEY_CHECK.to_string())]);
    assert!(!w.is_valid(&old.access).await);

    let session = w.login().await;
    assert_eq!(session.key_check, None);
    assert_ne!(session.epoch, old.epoch);

    admin::purge_retired(&w.server, &mut w.answers(&[EMAIL]), EMAIL).await.unwrap();
    assert_eq!(w.count("records_retired").await, 0);
}
