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

    /// Writes the output to the process's own streams and returns the exit code of the run. A closed stream is
    /// not an error.
    pub fn flush(&self, code: i32) -> i32 {
        self.write_to(code, &mut io::stdout(), &mut io::stderr())
    }

    fn write_to(&self, code: i32, stdout: &mut impl Write, stderr: &mut impl Write) -> i32 {
        let written = stdout
            .write_all(&encode(&self.stdout))
            .and_then(|()| stdout.flush());
        let _ = stderr.write_all(&encode(&self.stderr));
        match written {
            Err(error) if error.kind() != io::ErrorKind::BrokenPipe => {
                let _ = writeln!(stderr, "ERROR: could not write to stdout: {error}");
                if code == 0 { 1 } else { code }
            }
            _ => code,
        }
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
            output.warn(&exit.message);
            exit.code
        }
    };
    Finished { code, output }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Failing(io::ErrorKind);

    impl Write for Failing {
        fn write(&mut self, _: &[u8]) -> io::Result<usize> {
            Err(self.0.into())
        }

        fn flush(&mut self) -> io::Result<()> {
            Err(self.0.into())
        }
    }

    /// Accepts every write and fails on flush, as a buffered stream on a full disk can.
    struct FailingFlush;

    impl Write for FailingFlush {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            Ok(bytes.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Err(io::ErrorKind::StorageFull.into())
        }
    }

    fn output() -> Output {
        let mut output = Output::default();
        output.print("STEP=done");
        output.warn("a warning");
        output
    }

    #[test]
    fn a_failed_write_to_stdout_is_an_error() {
        let mut stderr = Vec::new();
        let code = output().write_to(0, &mut Failing(io::ErrorKind::StorageFull), &mut stderr);
        assert_eq!(code, 1);
        let stderr = String::from_utf8(stderr).unwrap();
        assert!(stderr.starts_with("a warning\nERROR: could not write to stdout: "));
    }

    #[test]
    fn a_failed_flush_of_stdout_is_an_error() {
        assert_eq!(output().write_to(0, &mut FailingFlush, &mut Vec::new()), 1);
    }

    #[test]
    fn a_failed_write_keeps_the_exit_code_of_the_command() {
        let mut stdout = Failing(io::ErrorKind::StorageFull);
        assert_eq!(output().write_to(2, &mut stdout, &mut Vec::new()), 2);
    }

    #[test]
    fn a_closed_stdout_is_not_an_error() {
        let mut stderr = Vec::new();
        let code = output().write_to(0, &mut Failing(io::ErrorKind::BrokenPipe), &mut stderr);
        assert_eq!(code, 0);
        assert_eq!(stderr, b"a warning\n");
    }
}
