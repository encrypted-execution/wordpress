# Instructions to Delete Old Docker Images

The following old Docker images should be deleted from GitHub Container Registry to avoid confusion:

## Images to Delete

1. **wordpress** - `ghcr.io/encrypted-execution/wordpress`
2. **encrypted-wordpress** - `ghcr.io/encrypted-execution/encrypted-wordpress`
3. **wordpress-php8.5-apache** - `ghcr.io/encrypted-execution/wordpress-php8.5-apache`

## How to Delete

### Via GitHub Web UI

1. Go to https://github.com/orgs/encrypted-execution/packages
2. Find each package listed above
3. Click on the package
4. Go to "Package settings" (bottom right)
5. Scroll to "Danger Zone"
6. Click "Delete this package"
7. Confirm deletion

### Via GitHub CLI (requires delete:packages scope)

```bash
# Delete wordpress
gh api --method DELETE /orgs/encrypted-execution/packages/container/wordpress

# Delete encrypted-wordpress
gh api --method DELETE /orgs/encrypted-execution/packages/container/encrypted-wordpress

# Delete wordpress-php8.5-apache
gh api --method DELETE /orgs/encrypted-execution/packages/container/wordpress-php8.5-apache
```

## New Single Image

After deletion, the repository will publish only one image:

**encrypted-wordpress-php8.5-apache** - `ghcr.io/encrypted-execution/encrypted-wordpress-php8.5-apache:latest`

This is the complete WordPress image with Encrypted-Execution PHP 8.5 and Apache.
