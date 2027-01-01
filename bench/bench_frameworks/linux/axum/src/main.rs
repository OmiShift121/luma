use axum::{
    extract::Path,
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
struct Input {
    username: String,
    email: String,
}

#[derive(Serialize)]
struct User {
    id: u32,
    username: String,
    email: String,
}

#[derive(Serialize)]
struct Greeting {
    message: &'static str,
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let port: u16 = std::env::args().nth(1).unwrap().parse().unwrap();
    let app = Router::new()
        .route("/", get(|| async { "Hello, World!" }))
        .route(
            "/json",
            get(|| async {
                Json(Greeting {
                    message: "Hello, World!",
                })
            }),
        )
        .route(
            "/api/users/{id}",
            get(|Path(id): Path<u32>| async move {
                Json(User {
                    id,
                    username: format!("user{id}"),
                    email: format!("user{id}@example.com"),
                })
            }),
        )
        .route(
            "/api/users",
            post(|Json(input): Json<Input>| async move {
                (
                    StatusCode::CREATED,
                    Json(User {
                        id: 3,
                        username: input.username,
                        email: input.email,
                    }),
                )
            }),
        );
    let socket = tokio::net::TcpListener::bind(("127.0.0.1", port))
        .await
        .unwrap();
    axum::serve(socket, app).await.unwrap();
}
