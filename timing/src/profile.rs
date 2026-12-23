//! Versioned config profiles (ruling 7, timing-model.md §4).
//!
//! A profile selects, per component, an implementation name plus
//! parameters. An omitted component (or parameter) takes the shipped
//! default. Sweeps are profile deltas: a second profile file merged
//! over the base, key by key. Every report cites profile + trace +
//! compiler variant.
//!
//! Format: a TOML subset — `[component]` sections, `key = value`
//! with integer / boolean / "string" values, `#` comments. No arrays,
//! no nested tables, no floats: parameters are cycle counts, sizes
//! and counts, all integral by design. Anything outside the subset
//! is a parse error, never silently ignored.

use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq)]
pub enum Value {
    Int(i64),
    Bool(bool),
    Str(String),
}

impl Value {
    pub fn as_int(&self) -> Option<i64> {
        match self {
            Value::Int(v) => Some(*v),
            Value::Bool(b) => Some(*b as i64),
            Value::Str(_) => None,
        }
    }
    pub fn as_str(&self) -> Option<&str> {
        match self {
            Value::Str(s) => Some(s),
            _ => None,
        }
    }
}

/// component name -> (key -> value). The `impl` key names the
/// implementation; all other keys are its parameters.
#[derive(Clone, Debug, Default)]
pub struct Profile {
    pub name: String,
    pub components: BTreeMap<String, BTreeMap<String, Value>>,
}

impl Profile {
    pub fn parse(name: &str, text: &str) -> Result<Profile, String> {
        let mut p = Profile {
            name: name.to_string(),
            components: BTreeMap::new(),
        };
        let mut section = String::new();
        for (lineno, raw) in text.lines().enumerate() {
            let line = strip_comment(raw).trim();
            if line.is_empty() {
                continue;
            }
            if let Some(rest) = line.strip_prefix('[') {
                let sec = rest
                    .strip_suffix(']')
                    .ok_or_else(|| format!("profile line {}: bad section", lineno + 1))?;
                section = sec.trim().to_string();
                if section.is_empty() || section.contains(|c: char| c.is_whitespace()) {
                    return Err(format!("profile line {}: bad section name", lineno + 1));
                }
                p.components.entry(section.clone()).or_default();
                continue;
            }
            let (key, val) = line
                .split_once('=')
                .ok_or_else(|| format!("profile line {}: expected key = value", lineno + 1))?;
            if section.is_empty() {
                return Err(format!(
                    "profile line {}: key outside any [component] section",
                    lineno + 1
                ));
            }
            let key = key.trim().to_string();
            let val = parse_value(val.trim())
                .map_err(|e| format!("profile line {}: {e}", lineno + 1))?;
            let entry = p.components.entry(section.clone()).or_default();
            if entry.insert(key.clone(), val).is_some() {
                return Err(format!(
                    "profile line {}: duplicate key {section}.{key}",
                    lineno + 1
                ));
            }
        }
        Ok(p)
    }

    /// Merge a delta profile over this one, key by key (sweeps).
    pub fn merge(&mut self, delta: &Profile) {
        for (comp, keys) in &delta.components {
            let entry = self.components.entry(comp.clone()).or_default();
            for (k, v) in keys {
                entry.insert(k.clone(), v.clone());
            }
        }
        self.name = format!("{}+{}", self.name, delta.name);
    }

    pub fn impl_name<'a>(&'a self, component: &str, default: &'a str) -> &'a str {
        self.components
            .get(component)
            .and_then(|c| c.get("impl"))
            .and_then(|v| v.as_str())
            .unwrap_or(default)
    }

    /// Integer parameter with shipped default. A present but
    /// non-integer value is an error at component construction time
    /// (see `check_keys`), so here it falls back to the default only
    /// when absent.
    pub fn int(&self, component: &str, key: &str, default: i64) -> i64 {
        self.components
            .get(component)
            .and_then(|c| c.get(key))
            .and_then(|v| v.as_int())
            .unwrap_or(default)
    }

    pub fn bool(&self, component: &str, key: &str, default: bool) -> bool {
        self.int(component, key, default as i64) != 0
    }

    /// Reject unknown components / keys so a typo in a profile delta
    /// cannot silently measure the default machine. `known` maps
    /// component -> accepted parameter keys (excluding `impl`).
    pub fn check_keys(&self, known: &[(&str, &[&str])]) -> Result<(), String> {
        for (comp, keys) in &self.components {
            let accepted = known
                .iter()
                .find(|(c, _)| c == comp)
                .map(|(_, ks)| *ks)
                .ok_or_else(|| format!("profile: unknown component [{comp}]"))?;
            for (k, v) in keys {
                if k == "impl" {
                    if v.as_str().is_none() {
                        return Err(format!("profile: {comp}.impl must be a string"));
                    }
                    continue;
                }
                if !accepted.contains(&k.as_str()) {
                    return Err(format!(
                        "profile: unknown key {comp}.{k} (accepted: {})",
                        accepted.join(", ")
                    ));
                }
                if v.as_int().is_none() {
                    return Err(format!("profile: {comp}.{k} must be an integer"));
                }
            }
        }
        Ok(())
    }
}

fn strip_comment(line: &str) -> &str {
    // `#` inside a quoted string is not a comment; profile strings
    // are impl names, which never contain `#`, but stay correct.
    let mut in_str = false;
    for (i, c) in line.char_indices() {
        match c {
            '"' => in_str = !in_str,
            '#' if !in_str => return &line[..i],
            _ => {}
        }
    }
    line
}

fn parse_value(s: &str) -> Result<Value, String> {
    if let Some(rest) = s.strip_prefix('"') {
        let inner = rest
            .strip_suffix('"')
            .ok_or_else(|| "unterminated string".to_string())?;
        return Ok(Value::Str(inner.to_string()));
    }
    match s {
        "true" => return Ok(Value::Bool(true)),
        "false" => return Ok(Value::Bool(false)),
        _ => {}
    }
    // Integers, allowing TOML-style underscores and 0x hex.
    let cleaned: String = s.chars().filter(|&c| c != '_').collect();
    if let Some(hex) = cleaned.strip_prefix("0x") {
        return i64::from_str_radix(hex, 16)
            .map(Value::Int)
            .map_err(|_| format!("bad integer {s:?}"));
    }
    cleaned
        .parse::<i64>()
        .map(Value::Int)
        .map_err(|_| format!("bad value {s:?} (subset: int, bool, \"string\")"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_and_delta() {
        let base = Profile::parse(
            "base",
            "[predictor]\nimpl = \"gshare\"\nhistory_bits = 12 # comment\n[cache]\nl1d_kb = 32\n",
        )
        .unwrap();
        assert_eq!(base.impl_name("predictor", "ideal"), "gshare");
        assert_eq!(base.int("predictor", "history_bits", 10), 12);
        assert_eq!(base.int("cache", "l1d_ways", 8), 8);
        let mut merged = base.clone();
        merged.merge(&Profile::parse("delta", "[predictor]\nimpl = \"ideal\"\n").unwrap());
        assert_eq!(merged.impl_name("predictor", "gshare"), "ideal");
        assert_eq!(merged.int("predictor", "history_bits", 10), 12);
        assert_eq!(merged.name, "base+delta");
    }

    #[test]
    fn rejects_garbage() {
        assert!(Profile::parse("x", "key = 1\n").is_err());
        assert!(Profile::parse("x", "[a]\nk = 1.5\n").is_err());
        assert!(Profile::parse("x", "[a]\nk = 1\nk = 2\n").is_err());
        let p = Profile::parse("x", "[nope]\nk = 1\n").unwrap();
        assert!(p.check_keys(&[("cache", &["l1d_kb"])]).is_err());
    }
}
