# Reporting a security issue

Keep sensitive details out of public issues, pull requests and logs.
This includes problems in the compiler, generated programs, standard
library and installation tools.

Open [Luma's security advisories](https://github.com/luma-lang/luma/security/advisories).
If **Report a vulnerability** is available, use it to send a private
report. Otherwise, [request a private contact](https://github.com/luma-lang/luma/issues/new?title=Security%20contact%20request&body=How%20can%20I%20contact%20the%20maintainers%20privately%3F).
That request is **public**. Ask only how to reach a maintainer privately.
Wait for a private channel before sharing any technical details.

In the private report, include the output of `luma -vV` or the commit
you tested, the host and target, the affected component and the impact.
Include a small example using synthetic data if possible. Remove secrets,
personal information and private paths.

For ordinary bugs, use the [issue templates](https://github.com/luma-lang/luma/issues/new/choose).
