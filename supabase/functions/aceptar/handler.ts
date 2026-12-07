// MT-H5: accept an invitation choosing a password. The account is created only
// here, after the database confirms the link is still valid (MT-CA-8).
import { error, leerJson, primera, respuesta, type Resultado, revisarClave } from "../_shared/comun.ts";

export type Deps = {
  rpcServicio: (fn: string, args: Record<string, unknown>) => PromiseLike<Resultado>;
  crearUsuario: (email: string, clave: string) => Promise<{ id: string | null; error: string | null }>;
  cambiarClave: (id: string, clave: string) => Promise<{ error: string | null }>;
};

export function crearHandler(deps: Deps) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return error(405, "Usá POST.");
    const cuerpo = await leerJson(req);
    const token = typeof cuerpo?.token === "string" ? cuerpo.token : "";
    if (!token) return error(400, "Este link de invitación no es válido.");
    const problema = revisarClave(cuerpo?.password);
    if (problema) return error(400, problema);
    const clave = cuerpo!.password as string;

    // Reserves the invitation first: it can't be cancelled while the account is created.
    const revisada = await deps.rpcServicio("reservar_invitacion", { p_token: token });
    if (revisada.error) return error(400, revisada.error.message);
    const inv = primera<{ email: string }>(revisada.data);
    if (!inv) return error(400, "Este link de invitación no es válido.");

    const existente = await deps.rpcServicio("usuario_por_mail", { p_email: inv.email });
    let id = (existente.data as string | null) ?? null;
    if (id) {
      const { error: falla } = await deps.cambiarClave(id, clave);
      if (falla) return error(400, `No se pudo guardar tu contraseña: ${falla}`);
    } else {
      const creado = await deps.crearUsuario(inv.email, clave);
      if (creado.error || !creado.id) return error(400, `No se pudo crear tu cuenta: ${creado.error ?? "sin detalle"}`);
      id = creado.id;
    }

    const aceptada = await deps.rpcServicio("aceptar_invitacion", { p_token: token, p_user: id });
    if (aceptada.error) return error(400, aceptada.error.message);
    const fila = primera<{ email: string; empresa: string }>(aceptada.data);
    return respuesta(200, { email: fila?.email ?? inv.email, empresa: fila?.empresa ?? "" });
  };
}
