use board::{rank_of, ranked, top, Entry};

fn e(p: &str, s: i64) -> Entry {
    Entry { player: p.to_string(), score: s }
}

#[test]
fn ties_break_by_name_and_do_not_depend_on_input_order() {
    let a = [e("bo", 5), e("al", 5), e("cy", 7)];
    let b = [e("cy", 7), e("al", 5), e("bo", 5)];
    assert_eq!(top(&a, 3), top(&b, 3));
    assert_eq!(top(&a, 3)[1].player, "al");
}

#[test]
fn competition_ranks_skip_after_a_tie() {
    let r = ranked(&[e("a", 90), e("b", 80), e("c", 80), e("d", 70)]);
    assert_eq!(r.iter().map(|x| x.rank).collect::<Vec<_>>(), vec![1, 2, 2, 4]);
}

#[test]
fn best_score_per_player_and_rank_of() {
    let es = [e("a", 1), e("a", 9), e("b", 5)];
    assert_eq!(top(&es, 5), vec![e("a", 9), e("b", 5)]);
    assert_eq!(rank_of(&es, "b"), Some(2));
    assert_eq!(rank_of(&es, "zz"), None);
}
