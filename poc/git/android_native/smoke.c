// Standalone NDK check of the native artifacts shipped in git2dart_binaries.
// Run inside a fresh disposable directory, with the release's matching headers.
#include <git2.h>
#include <stdio.h>
#include <stdlib.h>

static void check(int code, const char *step) {
    if (code < 0) {
        const git_error *error = git_error_last();
        fprintf(stderr, "%s: %s\n", step, error ? error->message : "native error");
        exit(EXIT_FAILURE);
    }
}

int main(void) {
    git_repository *repo, *clone;
    git_index *index;
    git_signature *author;
    git_tree *tree;
    git_oid tree_id, commit_id;
    git_reference *head;
    int major, minor, patch;
    check(git_libgit2_init(), "initialize");
    check(git_libgit2_version(&major, &minor, &patch), "version");
    check(git_repository_init(&repo, "origin", 0), "create repository");
    FILE *file = fopen("origin/notes.md", "wb");
    if (!file || fputs("Android native probe\n", file) == EOF || fclose(file) != 0)
        return EXIT_FAILURE;
    check(git_repository_index(&index, repo), "open index");
    check(git_index_add_bypath(index, "notes.md"), "stage");
    check(git_index_write(index), "flush index");
    check(git_index_write_tree(&tree_id, index), "write tree");
    check(git_tree_lookup(&tree, repo, &tree_id), "read tree");
    check(git_signature_now(&author, "Probe", "probe@example.invalid"), "signature");
    check(git_commit_create(&commit_id, repo, "HEAD", author, author, NULL,
                            "Android native commit", tree, 0, NULL), "commit");
    check(git_clone(&clone, "origin", "clone", NULL), "local clone");
    check(git_repository_head(&head, clone), "read clone HEAD");
    if (!git_oid_equal(git_reference_target(head), &commit_id)) return EXIT_FAILURE;
    printf("libgit2 %d.%d.%d commit %s\n", major, minor, patch,
           git_oid_tostr_s(&commit_id));
    git_reference_free(head);
    git_repository_free(clone);
    git_signature_free(author);
    git_tree_free(tree);
    git_index_free(index);
    git_repository_free(repo);
    check(git_libgit2_shutdown(), "shutdown");
    return EXIT_SUCCESS;
}
