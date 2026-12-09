# Contributing

Thanks for helping. Bug reports, especially from real calls, are the most useful thing right now.

## Reporting a problem

[Open an issue](https://github.com/michaelsantos00/minutes/issues/new/choose) and pick "Something went wrong". It asks for your Minutes and macOS versions, your Mac, which speech engine and notes model you use, and what happened. Please don't attach recordings or transcripts of real meetings: describe them instead, or use the self-tests with audio you made yourself.

## Changing code

1. Install Xcode 27 and XcodeGen (`brew install xcodegen`).
2. Build with `./scripts/build.sh`. Never edit `Minutes.xcodeproj` by hand; change `project.yml` and the build script regenerates it.
3. Run the self-tests that cover your change. [CLAUDE.md](CLAUDE.md) lists them, along with how the app is put together and the conventions to follow. To try a change without touching your own meetings, use `./scripts/install-test-copy.sh`.
4. Keep pull requests small and say what you tested.

## License

Minutes is under the PolyForm Noncommercial License 1.0.0. By contributing, you agree that your contribution is licensed under the same terms, and that the project's author may also license it under other terms.
