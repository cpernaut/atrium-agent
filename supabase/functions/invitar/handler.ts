// MT-H3, MT-H4: invite (or re-send an invitation) and mail the link.
// Who may invite, the cupo and D1 are checked by the database functions,
// called WITH THE CALLER'S LOGIN (crear_invitacion / renovar_invitacion).
import { error, leerJson, primera, respuesta, type Resultado } from "../_shared/comun.ts";
import { type Mail, mailInvitacion } from "../_shared/mails.ts";

export type Deps = {
  appUrl: string;
  mailConfigurado: boolean;
  rpcComoUsuario: (authorization: string, fn: string, args: Record<string, unknown>) => PromiseLike<Resultado>;
  rpcServicio: (fn: string, args: Record<string, unknown>) => PromiseLike<Resultado>;
  enviar: (para: string, mail: Mail) => Promise<void>;
};

type Fila = { id: number; token: string; email: string; rol: string; empresa: string; vence: string };

export function crearHandler(deps: Deps) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return error(405, "Usá POST.");
    const authorization = req.headers.get("Authorization") ?? "";
    if (!authorization.startsWith("Bearer ")) return error(401, "Tenés que entrar a la app para invitar.");
    if (!deps.mailConfigurado) {
      return error(
        503,
        "Los mails todavía no están configurados (falta RESEND_API_KEY): no se mandó ninguna invitación.",
      );
    }
    const cuerpo = await leerJson(req);
    if (!cuerpo) return error(400, "Pedido inválido.");

    const { data, error: falla } = cuerpo.reenviar != null
      ? await deps.rpcComoUsuario(authorization, "renovar_invitacion", { p_id: Number(cuerpo.reenviar) })
      : await deps.rpcComoUsuario(authorization, "crear_invitacion", {
        p_email: String(cuerpo.email ?? ""),
        p_rol: String(cuerpo.rol ?? "usuario"),
        p_empresa: cuerpo.empresa_id == null ? null : Number(cuerpo.empresa_id),
      });
    if (falla) return error(400, falla.message);
    const fila = primera<Fila>(data);
    if (!fila) return error(500, "No se pudo crear la invitación.");

    const link = `${deps.appUrl.replace(/\/+$/, "")}/?invitacion=${encodeURIComponent(fila.token)}`;
    try {
      await deps.enviar(fila.email, mailInvitacion({ empresa: fila.empresa, rol: fila.rol, link, vence: fila.vence }));
    } catch (e) {
      return error(
        502,
        `La invitación quedó creada pero no se pudo mandar el mail (${(e as Error).message}). Probá «Reenviar».`,
      );
    }
    await deps.rpcServicio("invitacion_enviada", { p_id: fila.id });
    return respuesta(200, { id: fila.id, email: fila.email, vence: fila.vence });
  };
}
