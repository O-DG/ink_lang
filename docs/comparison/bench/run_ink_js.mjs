// runs a program built with `ink build x.ink --target=js` under Node
import { instantiate } from '../../../playground/host.js';
const program = (await import(new URL(process.argv[2], import.meta.url))).default;
instantiate(program, { allow: ['io'], stdout: (b) => process.stdout.write(b), stderr: (b) => process.stderr.write(b) }).run();
