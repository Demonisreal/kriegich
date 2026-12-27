// Eingabe: gelesene Angebote, Ausgabe: was nach take und merge bleibt; mit „passt“ je Paar aus Sache und Angebot die Stufe
use domain::flyer::{FlyerRead, fits, merge, take};
use serde_json::json;

fn main() {
    let input = std::io::stdin();
    if std::env::args().nth(1).as_deref() == Some("passt") {
        let pairs: Vec<(String, FlyerRead)> = serde_json::from_reader(input).unwrap();
        let steps: Vec<_> = pairs.iter().map(|(thing, read)| format!("{:?}", fits(thing, &take(read), None))).collect();
        println!("{}", json!(steps));
        return;
    }
    let read: Vec<FlyerRead> = serde_json::from_reader(input).unwrap();
    let offers: Vec<_> = read.iter().map(take).collect();
    let kept: Vec<_> = merge(&offers).into_iter().map(|(at, trust)| json!({"at": at, "trust": format!("{trust:?}")})).collect();
    println!("{}", json!(kept));
}
