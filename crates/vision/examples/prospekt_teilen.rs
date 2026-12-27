// teilt eine Seite wie die App: cargo run -p vision --example prospekt_teilen -- seite.jpg <ziel> <nummer>
fn main() {
    let args: Vec<_> = std::env::args().collect();
    let jpeg = std::fs::read(&args[1]).unwrap();
    let parts = vision::flyer(&jpeg, 0.0, 0.0, &[]).unwrap().expect("zu lang");
    for (n, part) in (1..).zip(&parts) {
        std::fs::write(format!("{}/prospekt-{}-{n}.jpg", args[2], args[3]), part).unwrap();
    }
    println!("Bild {}: {} Teile", args[3], parts.len());
}
