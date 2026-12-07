// MT-H7 «Olvidé mi contraseña»: mails a one-time link (Supabase's own, 1 hour)
// only to active users, and always answers the same, so nobody can find out
// which mails have an account.
import { leerJson, normalizarMail, respuesta, type Resultado } from "../_shared/comun.ts";
import { type Mail, mailRecuperacion } from "../_shared/mails.ts";

export type Deps = {
  appUrl: string;
  mailConfigurado: boolean;
  rpcServicio: (fn: string, args: Record<string, unknown>) => PromiseLike<Resultado>;
  linkDeRecuperacion: (email: string) => Promise<string | null>; // hashed token
  enviar: (para: string, mail: Mail) => Promise<void>;
  registrar?: (mensaje: string) => void;
};

export const MENSAJE = "Si ese mail tiene una cuenta activa, te mandamos un link para elegir una contraseña nueva. " +
  "Vale por 1 hora; revisá también el correo no deseado.";

export function crearHandler(deps: Deps) {
  const log = deps.registrar ?? ((m: string) => console.error(m));
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return respuesta(405, { error: "Usá POST." });
    const cuerpo = await leerJson(req);
    const email = normalizarMail(cuerpo?.email);
    if (!email) return respuesta(400, { error: "Escribí un mail válido." });
    if (!deps.mailConfigurado) {
      return respuesta(503, { error: "Los mails todavía no están configurados: pedile ayuda al administrador." });
    }
    try {
      const { data, error } = await deps.rpcServicio("puede_recuperar", { p_email: email });
      if (error) throw new Error(error.message);
      if (data === true) {
        const hash = await deps.linkDeRecuperacion(email);
        if (!hash) throw new Error("Supabase no devolvió el link");
        const link = `${deps.appUrl.replace(/\/+$/, "")}/?recuperar=${encodeURIComponent(hash)}`;
        await deps.enviar(email, mailRecuperacion({ link }));
      }
    } catch (e) {
      log(`recuperar: ${(e as Error).message}`); // the same answer either way
    }
    return respuesta(200, { mensaje: MENSAJE });
  };
}
