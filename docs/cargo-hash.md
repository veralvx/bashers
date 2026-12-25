# cargo-hash, and the hashes a crate needs in Nix

`rustPlatform.buildRustPackage` over a crate of crates.io needs two hashes, which come from different
places:

| hash        | covers                       | obtained from  |
| ----------- | ---------------------------- | -------------- |
| `src.hash`  | the crate, unpacked          | `cargo-hash`   |
| `cargoHash` | the vendored dependency tree | a failed build |

## `src.hash`

```sh
cargo-hash --crate imi --version 0.4.4
cargo-hash -c imi # the newest that is not yanked
```

crates.io's index gives a checksum for each version, and it is not this hash: it is of the `.crate`
file, while `fetchCrate` unpacks the crate and Nix hashes the directory. The tool uses the checksum
to check its download, unpacks it, and prints the directory's hash.

The index's path depends on the length of the name, which must be lower-case:

| length    | path                                 | example         |
| --------- | ------------------------------------ | --------------- |
| 1         | `1/<name>`                           | `1/a`           |
| 2         | `2/<name>`                           | `2/fd`          |
| 3         | `3/<first letter>/<name>`            | `3/i/imi`       |
| 4 or more | `<letters 1-2>/<letters 3-4>/<name>` | `ri/pg/ripgrep` |

## `cargoHash`

It covers what `Cargo.lock` resolves to, so only fetching all of it tells. Write a hash that is
wrong, build, and copy the right one from the failure:

```nix
cargoHash = lib.fakeHash;
```

```text
error: hash mismatch in fixed-output derivation '/nix/store/...-imi-0.4.4-vendor.drv':
         specified: sha256-AAAA...
            got:    sha256-<the one to paste>
```

Read the derivation's name: if it is the source's and not the `vendor` one, `src.hash` is what is
wrong.

A new version changes both, even when no dependency moved: the lock file holds the crate's own
version.

A package left at `lib.fakeHash` still evaluates: `nix flake check --no-build` passes, and only its
build fails.

`cargoLock.lockFile` and `cargoVendorDir` need no such hash. They move the pin into files that you
keep in step with the version by hand.

A crate's test that needs the network or the machine's hardware fails in Nix's sandbox. Skip that one
with `checkFlags = [ "--skip=module::tests::name" ];`: `doCheck = false` drops all the others too.
