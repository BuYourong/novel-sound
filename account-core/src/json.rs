//! Small JSON scalar conversion used by device registration diagnostics.

use serde_json::Value;

/// Go's `pickStr`: string as-is, scalar values as their decimal/text form.
pub fn value_to_string(value: &Value) -> Option<String> {
    match value {
        Value::String(text) => Some(text.clone()),
        Value::Number(number) => {
            if let Some(value) = number.as_i64() {
                Some(value.to_string())
            } else if let Some(value) = number.as_u64() {
                Some(value.to_string())
            } else if let Some(value) = number.as_f64() {
                if value != 0.0 {
                    Some((value as i64).to_string())
                } else {
                    None
                }
            } else {
                None
            }
        }
        Value::Bool(flag) => Some(flag.to_string()),
        _ => None,
    }
}
