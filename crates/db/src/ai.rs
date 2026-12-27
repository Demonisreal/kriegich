use chrono::NaiveDate;
use sqlx::PgPool;

pub async fn book(pool: &PgPool, day: NaiveDate, max: i32) -> sqlx::Result<bool> {
    let shared = "insert into ai_usage (day, count) values ($1, 1)
         on conflict (day) do update set count = ai_usage.count + 1 where ai_usage.count < $2";
    count(pool, shared, day, max).await
}

pub async fn book_garment(pool: &PgPool, day: NaiveDate, max: i32) -> sqlx::Result<bool> {
    let own = "insert into ai_usage (day, count, garments) values ($1, 0, 1)
         on conflict (day) do update set garments = ai_usage.garments + 1 where ai_usage.garments < $2";
    count(pool, own, day, max).await
}

async fn count(pool: &PgPool, sql: &'static str, day: NaiveDate, max: i32) -> sqlx::Result<bool> {
    let booked = sqlx::query(sql).bind(day).bind(max).execute(pool).await?;
    Ok(booked.rows_affected() == 1)
}
