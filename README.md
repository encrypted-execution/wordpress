

## Wordpress on Encrypted PHP

This is a wordpress docker image that runs on [encrypted](https://encrypted-execution.com) [php](https://github.com/encrypted-execution/php).

## How to Use this Repo

Both directories contain a build script (publish-image.sh) and a run script (run.sh).

To start WordPress without Encryption simply run the run script:

```bash
./run.sh
```

In this mode you can add plugins, themes, or any other php files.

To then start the same WordPress site with Encrypted Execution enabled run the run script with the encrypted arguement:

```bash
./run.sh encrypted
```

Its that simple. You can configure your own website and database as well, we have just provided tools to get you started with a simple use case.
