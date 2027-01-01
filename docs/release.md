# Release the kit

A person decides to release: it changes every repo that uses the kit on Actions. An agent does these steps only
when the repo's owner asks.

1. Prove the change on a sandbox first: [Check a change](../AGENTS.md#check-a-change). Nothing moves `v2` without it.
2. Merge the PR (squash).
3. On the merged `main`, move the tag: `git tag -f v2 && git push -f origin v2`. Every repo calls the workflows at
   `@v2`, and they fetch the guard and the other helpers at `kit-ref`, `v2` too. `v1` is frozen: never move it.
4. Repos whose stub lacks a new input need it added by hand; `install.sh --update --check <repo>` tells you which.

**Gates.** A change to `stacks/*/check.sh` reaches repos already onboarded through `update`, not through the tag.
`install.sh` recognises an unedited gate from an older kit by its content, against every version of
`stacks/<stack>/check.sh` in the kit's git history (a make gate rendered with the targets it records), and
replaces it; an edited gate is only reported. So never rewrite a released `stacks/*/check.sh` commit, and keep
the kit a full clone (`get.sh` makes one).
