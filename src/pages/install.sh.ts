import type { APIRoute } from 'astro';
import { COSIGN, LINKS } from '../consts';
import installer from '../lib/install.sh?raw';
import { betaUpdaterTag } from '../lib/vela';

// Serve the same release and Cosign checksums as the manual instructions.
export const GET: APIRoute = async () => {
  const script = installer
    .replaceAll('@BETA_TAG@', await betaUpdaterTag())
    .replace('@REPO@', LINKS.repo)
    .replaceAll('@COSIGN_VERSION@', COSIGN.version)
    .replace('@RPM_FILE@', COSIGN.rpm.file)
    .replace('@RPM_SHA256@', COSIGN.rpm.sha256)
    .replace('@DEB_FILE@', COSIGN.deb.file)
    .replace('@DEB_SHA256@', COSIGN.deb.sha256);
  return new Response(script, { headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
};
