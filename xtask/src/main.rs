use std::ffi::OsString;
use std::path::PathBuf;
use std::process::ExitCode;

const USAGE: &str = "usage: cargo xtask (build [OUT_DIR] | check | publish MESSAGE | test | ci)";

#[derive(Debug, PartialEq)]
enum Command {
    Build(Option<PathBuf>),
    Check,
    Publish(String),
    Test,
    Ci,
}

fn parse_args(args: &[OsString]) -> Option<Command> {
    let (name, rest) = args.split_first()?;
    match (name.to_str()?, rest) {
        ("build", []) => Some(Command::Build(None)),
        ("build", [out]) => Some(Command::Build(Some(PathBuf::from(out)))),
        ("check", []) => Some(Command::Check),
        ("publish", [message]) => Some(Command::Publish(message.to_str()?.to_string())),
        ("test", []) => Some(Command::Test),
        ("ci", []) => Some(Command::Ci),
        _ => None,
    }
}

fn run(command: Command) -> Result<ExitCode, String> {
    let root = xtask::workspace_root();
    match command {
        Command::Build(out) => {
            let out = out
                .map(|out| std::env::current_dir().map(|cwd| cwd.join(out)))
                .transpose()
                .map_err(|err| err.to_string())?;
            xtask::build(&root, out.as_deref()).map_err(|err| err.to_string())?;
            Ok(ExitCode::SUCCESS)
        }
        Command::Check => {
            let problems = xtask::check(&root).map_err(|err| err.to_string())?;
            for problem in &problems {
                println!("{problem}");
            }
            Ok(if problems.is_empty() {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            })
        }
        Command::Publish(message) => {
            let published = xtask::publish(&root, &message, &[]).map_err(|err| err.to_string())?;
            println!("{published}");
            Ok(ExitCode::SUCCESS)
        }
        Command::Test => {
            xtask::test(&root).map_err(|err| err.to_string())?;
            Ok(ExitCode::SUCCESS)
        }
        Command::Ci => {
            xtask::ci(&root).map_err(|err| err.to_string())?;
            Ok(ExitCode::SUCCESS)
        }
    }
}

fn main() -> ExitCode {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let Some(command) = parse_args(&args) else {
        eprintln!("{USAGE}");
        return ExitCode::FAILURE;
    };
    match run(command) {
        Ok(code) => code,
        Err(message) => {
            eprintln!("xtask: {message}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(args: &[&str]) -> Option<Command> {
        let args: Vec<OsString> = args.iter().map(OsString::from).collect();
        parse_args(&args)
    }

    #[test]
    fn arguments_map_to_commands() {
        assert_eq!(parse(&[]), None);
        assert_eq!(parse(&["build"]), Some(Command::Build(None)));
        assert_eq!(
            parse(&["build", "a"]),
            Some(Command::Build(Some(PathBuf::from("a"))))
        );
        assert_eq!(parse(&["build", "a", "b"]), None);
        assert_eq!(parse(&["check"]), Some(Command::Check));
        assert_eq!(parse(&["check", "x"]), None);
        assert_eq!(parse(&["publish"]), None);
        assert_eq!(
            parse(&["publish", "m"]),
            Some(Command::Publish("m".to_string()))
        );
        assert_eq!(parse(&["publish", "m", "n"]), None);
        assert_eq!(parse(&["test"]), Some(Command::Test));
        assert_eq!(parse(&["ci"]), Some(Command::Ci));
        assert_eq!(parse(&["test", "x"]), None);
        assert_eq!(parse(&["ci", "x"]), None);
    }
}
