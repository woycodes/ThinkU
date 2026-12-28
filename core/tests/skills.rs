use thinku_core::skills::{prompt_index, Skills};

const SKILL: &str = "---\nname: rapi\ndescription: Merapikan kode\n---\nIsi petunjuk.\n";

fn setup() -> (tempfile::TempDir, Skills) {
    let d = tempfile::tempdir().unwrap();
    let s = Skills::new(&d.path().join("skills"));
    (d, s)
}

#[test]
fn install_md_file() {
    let (d, s) = setup();
    std::fs::write(d.path().join("x.md"), SKILL).unwrap();
    assert_eq!(s.install(&d.path().join("x.md")).unwrap().name, "rapi");
    assert!(s.body("rapi").unwrap().contains("Isi petunjuk."));
    assert!(prompt_index(&s.list()).contains("rapi: Merapikan kode"));
}

#[test]
fn install_folder_keeps_extra_files() {
    let (d, s) = setup();
    let src = d.path().join("src");
    std::fs::create_dir_all(src.join("ref")).unwrap();
    std::fs::write(src.join("SKILL.md"), SKILL).unwrap();
    std::fs::write(src.join("ref/a.txt"), "a").unwrap();
    s.install(&src).unwrap();
    assert!(d.path().join("skills/rapi/ref/a.txt").exists());
    // Reinstalling from the installed copy must not destroy it.
    s.install(&d.path().join("skills/rapi")).unwrap();
    assert!(d.path().join("skills/rapi/ref/a.txt").exists());
}

#[test]
fn multiline_description_is_joined() {
    let (d, s) = setup();
    for (i, desc) in ["description: >\n  baris satu\n  baris dua", "description: |-\n  baris satu\n  baris dua", "description: baris satu\n  baris dua", "description: \"baris satu baris dua\""].iter().enumerate() {
        let p = d.path().join(format!("{i}.md"));
        std::fs::write(&p, format!("---\r\nname: s{i}\r\n{desc}\r\nversion: 1\r\n---\r\nb")).unwrap();
        assert_eq!(s.install(&p).unwrap().description, "baris satu baris dua", "{i}");
    }
}

#[test]
fn missing_frontmatter_is_error() {
    let (d, s) = setup();
    for text in ["halo", "---\nname: a\n---\n", "---\ndescription: a\n---\n"] {
        std::fs::write(d.path().join("x.md"), text).unwrap();
        assert!(s.install(&d.path().join("x.md")).is_err());
    }
    assert!(s.list().is_empty());
}

#[test]
fn traversal_name_is_rejected() {
    let (d, s) = setup();
    std::fs::write(d.path().join("x.md"), "---\nname: ../x\ndescription: d\n---\n").unwrap();
    assert!(s.install(&d.path().join("x.md")).is_err());
    assert!(!d.path().join("x").exists());
    std::fs::write(d.path().join("keep"), "1").unwrap();
    assert!(s.delete("..").is_err());
    assert!(d.path().join("keep").exists());
}

#[test]
fn disabled_skill_hidden_from_body_and_index() {
    let (d, s) = setup();
    std::fs::write(d.path().join("x.md"), SKILL).unwrap();
    s.install(&d.path().join("x.md")).unwrap();
    s.set_enabled("rapi", false).unwrap();
    assert!(s.body("rapi").is_none() && !s.list()[0].enabled);
    assert!(!prompt_index(&s.list()).contains("rapi"));
    s.set_enabled("rapi", true).unwrap();
    assert!(s.body("rapi").is_some());
    s.delete("rapi").unwrap();
    assert!(s.list().is_empty());
}

#[test]
fn folder_with_symlinked_skill_file_installs() {
    let (d, s) = setup();
    let src = d.path().join("src");
    std::fs::create_dir(&src).unwrap();
    std::fs::write(d.path().join("asli.md"), SKILL).unwrap();
    std::os::unix::fs::symlink(d.path().join("asli.md"), src.join("SKILL.md")).unwrap();
    s.install(&src).unwrap();
    assert!(s.body("rapi").is_some());
}
