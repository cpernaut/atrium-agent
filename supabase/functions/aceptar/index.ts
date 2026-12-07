import { createClient } from "npm:@supabase/supabase-js@2";
import { crearHandler } from "./handler.ts";

const servicio = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(crearHandler({
  rpcServicio: (fn, args) => servicio.rpc(fn, args),
  crearUsuario: async (email, clave) => {
    const { data, error } = await servicio.auth.admin.createUser({ email, password: clave, email_confirm: true });
    return { id: data?.user?.id ?? null, error: error?.message ?? null };
  },
  cambiarClave: async (id, clave) => {
    const { error } = await servicio.auth.admin.updateUserById(id, { password: clave, email_confirm: true });
    return { error: error?.message ?? null };
  },
}));
