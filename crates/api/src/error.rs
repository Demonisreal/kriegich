use api_types::{ErrorCode, ErrorResp};
use axum::Json;
use axum::extract::FromRequest;
use axum::extract::rejection::JsonRejection;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};

#[derive(Debug)]
pub struct ApiError(pub ErrorResp);

impl ApiError {
    pub fn too_many(retry_after: u64) -> Self {
        Self(ErrorResp { error: ErrorCode::TooMany, retry_after: Some(retry_after) })
    }

    pub fn internal(why: impl std::fmt::Display) -> Self {
        tracing::error!("{why}");
        ErrorCode::Internal.into()
    }
}

impl From<ErrorCode> for ApiError {
    fn from(error: ErrorCode) -> Self {
        Self(ErrorResp { error, retry_after: None })
    }
}

impl From<sqlx::Error> for ApiError {
    fn from(e: sqlx::Error) -> Self {
        Self::internal(format_args!("Datenbank: {e}"))
    }
}

impl From<getrandom::Error> for ApiError {
    fn from(e: getrandom::Error) -> Self {
        Self::internal(e)
    }
}

impl From<JsonRejection> for ApiError {
    fn from(e: JsonRejection) -> Self {
        match e.status() {
            StatusCode::PAYLOAD_TOO_LARGE => ErrorCode::TooLarge.into(),
            _ => ErrorCode::BadRequest.into(),
        }
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let status = match self.0.error {
            ErrorCode::BadRequest | ErrorCode::BadPasskey => StatusCode::BAD_REQUEST,
            ErrorCode::Unauthorized | ErrorCode::BadLogin | ErrorCode::RefreshInvalid | ErrorCode::SessionRevoked => {
                StatusCode::UNAUTHORIZED
            }
            ErrorCode::LoginAgain | ErrorCode::InviteInvalid => StatusCode::FORBIDDEN,
            ErrorCode::NotFound => StatusCode::NOT_FOUND,
            ErrorCode::PairGone => StatusCode::GONE,
            ErrorCode::KeySet
            | ErrorCode::Resync
            | ErrorCode::KeyMismatch
            | ErrorCode::TakenOver
            | ErrorCode::Behind
            | ErrorCode::PasskeysFull
            | ErrorCode::PairTaken => StatusCode::CONFLICT,
            ErrorCode::TooLarge => StatusCode::PAYLOAD_TOO_LARGE,
            ErrorCode::TooMany | ErrorCode::AiLimit => StatusCode::TOO_MANY_REQUESTS,
            ErrorCode::AiUnreadable | ErrorCode::ReceiptTooLong => StatusCode::UNPROCESSABLE_ENTITY,
            ErrorCode::AiOff | ErrorCode::AiBusy => StatusCode::SERVICE_UNAVAILABLE,
            ErrorCode::Internal => StatusCode::INTERNAL_SERVER_ERROR,
        };
        (status, Json(self.0)).into_response()
    }
}

#[derive(FromRequest)]
#[from_request(via(axum::Json), rejection(ApiError))]
pub struct Body<T>(pub T);
