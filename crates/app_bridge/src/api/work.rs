pub struct WorkLook {
    pub emb: Vec<f32>,
    pub dark: bool,
    pub same: bool,
    pub score: Option<f32>,
}

pub fn work_look(jpeg: Vec<u8>, last: Option<Vec<f32>>) -> Result<WorkLook, String> {
    let look = vision::look(&jpeg, last.as_deref())?;
    Ok(WorkLook { emb: look.emb, dark: look.dark, same: look.same, score: look.score })
}
