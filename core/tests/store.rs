use serde_json::json;
use thinku_core::protocol::{Command, Event};
use thinku_core::store::{Message, Store};

#[test]
fn command_parses_send() {
    let c: Command = serde_json::from_str(r#"{"type":"send","chat_id":"a","text":"hi","model":"m"}"#).unwrap();
    assert!(matches!(c, Command::Send { chat_id, text, model, .. } if chat_id == "a" && text == "hi" && model == "m"));
}

#[test]
fn event_serializes_with_type() {
    let e = Event::TurnDone { chat_id: "a".into(), reason: "done".into() };
    assert_eq!(serde_json::to_value(&e).unwrap(), json!({"type":"turn_done","chat_id":"a","reason":"done"}));
}

#[test]
fn store_roundtrip_sorted_newest_first() {
    let d = tempfile::tempdir().unwrap();
    let s = Store::new(d.path());
    let mut a = s.create(None).unwrap();
    let b = s.create(None).unwrap();
    assert_eq!(a.title, "Chat baru");
    a.messages.push(Message::user("Perbaiki parser yang rusak pada berkas utama proyek ini segera"));
    std::thread::sleep(std::time::Duration::from_millis(5));
    s.save(&mut a).unwrap();
    assert_eq!(a.title.chars().count(), 40);
    let l = s.list();
    assert_eq!(l.iter().map(|c| c.id.clone()).collect::<Vec<_>>(), vec![a.id.clone(), b.id.clone()]);
    assert_eq!(s.load(&a.id).unwrap().messages.len(), 1);
    s.delete(&a.id).unwrap();
    assert_eq!(s.list().len(), 1);
}

#[test]
fn corrupt_chat_file_is_skipped() {
    let d = tempfile::tempdir().unwrap();
    let s = Store::new(d.path());
    s.create(None).unwrap();
    std::fs::write(d.path().join("chats/x.json"), "{oops").unwrap();
    assert_eq!(s.list().len(), 1);
}

#[test]
fn id_with_slash_is_rejected() {
    let d = tempfile::tempdir().unwrap();
    let s = Store::new(d.path());
    assert!(s.load("../x").is_err());
    assert!(s.delete("../x").is_err());
}
