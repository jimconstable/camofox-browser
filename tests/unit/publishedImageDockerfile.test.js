import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const workflow = fs.readFileSync(
  path.join(repoRoot, '.github/workflows/publish-image.yml'),
  'utf8'
);

describe('published image Dockerfile packaging', () => {
  it('packages and validates the MCP cookie module in the Dockerfile the publish workflow actually builds', () => {
    const match = workflow.match(/^\s*file:\s*(\S+)\s*$/m);
    expect(match).not.toBeNull();

    const dockerfile = fs.readFileSync(path.join(repoRoot, match[1]), 'utf8');
    expect(dockerfile).toMatch(/^COPY mcp\/ \.\/mcp\/$/m);
    expect(dockerfile).toMatch(/^RUN node -e "import\('\.\/lib\/cookies\.js'\)"$/m);
  });

  it('runs the published image with the same non-root runtime contract as Dockerfile', () => {
    const match = workflow.match(/^\s*file:\s*(\S+)\s*$/m);
    const published = fs.readFileSync(path.join(repoRoot, match[1]), 'utf8');
    const local = fs.readFileSync(path.join(repoRoot, 'Dockerfile'), 'utf8');
    for (const df of [published, local]) {
      expect(df).toMatch(/^ENV XDG_CACHE_HOME=\/opt\/camoufox-cache$/m);
      expect(df).toMatch(/^ENV CAMOUFOX_INSTALL_DIR=\/opt\/camoufox-cache\/camoufox$/m);
      expect(df).toMatch(/^ENV HOME=\/home\/camofox$/m);
      expect(df).toMatch(/useradd -u 1000 -g 0 /);
      expect(df).not.toMatch(/\/root\/\.cache\/camoufox/);
      // node replaces the shell so docker stop's SIGTERM reaches gracefulShutdown().
      expect(df).toMatch(/^CMD \["sh", "-c", "exec node [^"]*server\.js"\]$/m);
    }
    // The last USER before CMD is the non-root runtime user.
    const beforeCmd = published.slice(0, published.indexOf('CMD ['));
    expect([...beforeCmd.matchAll(/^USER (\S+)$/gm)].pop()?.[1]).toBe('1000');
    // The data-migration helper ships in the image (COPY scripts/).
    expect(published).toMatch(/^COPY scripts\/ \.\/scripts\/$/m);
  });
});
