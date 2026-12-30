//! The output of a command. A command collects its output here, so that one command can run another
//! and read what it printed.

use std::io::{self, Write};

use crate::text::encode;

#[derive(Default)]
pub struct Output {
    pub stdout: String,
    pub stderr: String,
}

impl Output {
    pub fn print(&mut self, line: impl AsRef<str>) {
        self.stdout.push_str(line.as_ref());
        self.stdout.push('\n');
    }

    pub fn warn(&mut self, line: impl AsRef<str>) {
        self.stderr.push_str(line.as_ref());
        self.stderr.push('\n');
    }

    /// Writes the output to the process's own streams. A closed stream is not an error.
    pub fn flush(&self) {
        let _ = io::stdout().write_all(&encode(&self.stdout));
        let _ = io::stdout().flush();
        let _ = io::stderr().write_all(&encode(&self.stderr));
    }
}

/// Ends a command early with an exit code, after `message` goes to stderr.
#[derive(Debug)]
pub struct Exit {
    pub code: i32,
    pub message: String,
}

impl Exit {
    pub fn error(code: i32, message: impl AsRef<str>) -> Exit {
        Exit {
            code,
            message: format!("ERROR: {}", message.as_ref()),
        }
    }
}

/// The finished run of a command.
pub struct Finished {
    pub code: i32,
    pub output: Output,
}

/// Runs a command and collects its exit code and output.
pub fn capture(command: impl FnOnce(&mut Output) -> Result<i32, Exit>) -> Finished {
    let mut output = Output::default();
    let code = match command(&mut output) {
        Ok(code) => code,
        Err(exit) => {
            if !exit.message.is_empty() {
                output.warn(&exit.message);
            }
            exit.code
        }
    };
    Finished { code, output }
}
