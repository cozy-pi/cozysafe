# Reporting a security problem

Found a way into a vault, a secret that leaks, or a build that is not what it says it is?
Please tell us in private first, so it can be fixed before others learn of it:

**[Report a vulnerability](https://github.com/cozy-pi/cozysafe/security/advisories/new)**
(GitHub, the Security tab of this repository). Only you and the maintainer see it.

Without a GitHub account, write to support@cozypi.com. Please do not open a public issue.

It helps to know the app's version (Settings → About), the device, the steps, and what
someone could get. Never send your vault password, your Recovery Key or a real vault: a new
test vault shows the same problem.

One person maintains Cozy Safe, so there is no bounty and no promised deadline. You get an
answer, the fix goes out as a normal release, and you are thanked by name if you wish.

## Versions that get fixes

The newest release on each store and on the
[releases page](https://github.com/cozy-pi/cozysafe/releases/latest). Older versions get no
fixes of their own: update the app. Your vaults stay as they are.

What the app protects against, and what it does not, is in the
[threat model](docs/threat-model.md); how the libraries and the builds are checked is in
[supply chain](docs/supply-chain.md).
