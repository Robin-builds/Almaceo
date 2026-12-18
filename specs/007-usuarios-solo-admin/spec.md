# Feature Specification: Solo un ADMIN gestiona usuarios

**Feature Branch**: `feat/usuarios-solo-admin` (por crear)

**Feature Directory**: `specs/007-usuarios-solo-admin/`

**Created**: 2026-12-17

**Status**: Implementada en Producción el 2026-12-17 — evidencia en [validacion.md](./validacion.md)

**Repo**: `Almaceo` (Android + `supabase/`). Solo cambia la base de datos.

**Input**: Borrador del dueño "Solo un ADMIN gestiona usuarios" (2026-12-17).

## Problema y usuario

La base permite que cualquier usuario autenticado modifique o elimine a cualquier usuario de su empresa. La
app oculta esas acciones al OPERADOR, pero una llamada directa a la API las ejecuta. Un OPERADOR puede así
ponerse rol ADMIN, entrar al dashboard, restablecer la contraseña del dueño o eliminarlo.

- **Usuario afectado:** el dueño de la empresa (ADMIN), que puede perder el control de su cuenta.
- **Fallo que esta spec hace imposible:** que alguien obtenga o quite permisos de administración sin que un
  ADMIN de esa empresa lo decida.

**Evidencia:** reproducido el 2026-12-17 en una base local desechable creada con las migraciones del repo. Un
OPERADOR cambió su rol a ADMIN y eliminó al ADMIN. No se ha comprobado en Producción.

## Relación con la constitución (v1.2.1 → v1.3.0)

| Regla | Situación |
|---|---|
| III. Aislamiento entre empresas | Se mantiene. FR-005 y FR-006 lo tocan y no pueden debilitarlo. |
| "Roles (ADMIN/OPERADOR) solo en la app, no en RLS" (Decisiones conscientes fuera de la constitución) | Contradecía esta spec. La v1.3.0 agrega la excepción para `usuarios`. |
| Ambientes: Sandbox → Producción | Aplica completa. |

**Puerta de entrada:** ✅ cumplida. La constitución 1.3.0 (2026-12-17) acota ese riesgo aceptado.
Para `usuarios`, el rol se hace cumplir en el servidor. Para los demás datos, la decisión no cambia.

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Un OPERADOR no puede darse ni quitar permisos (Priority: P1)

Como dueño, quiero que mis operadores no puedan administrar usuarios por ninguna vía, para no perder el
control de mi empresa.

**Why this priority**: es el hoyo de seguridad. Por sí sola, esta historia ya justifica publicar el cambio.

**Independent Test**: con la sesión de un OPERADOR, intentar cada operación directo contra la base.

**Acceptance Scenarios**:

1. **Given** un OPERADOR, **When** intenta ponerse rol ADMIN, **Then** su rol sigue siendo OPERADOR.
2. **Given** un OPERADOR, **When** intenta eliminar a un usuario, incluido él mismo, **Then** nadie se elimina.
3. **Given** un OPERADOR, **When** intenta dar de alta un usuario directo en la base, **Then** no se crea.

---

### User Story 2 — El ADMIN sigue gestionando su equipo (Priority: P1)

Como ADMIN, quiero cambiar roles, eliminar y registrar usuarios igual que hoy, para que el cierre del hoyo no
me quite funciones.

**Why this priority**: un arreglo que bloquea al ADMIN no se puede publicar.

**Independent Test**: con la sesión de un ADMIN, recorrer las tres acciones en la app Sandbox.

**Acceptance Scenarios**:

1. **Given** un ADMIN, **When** cambia el rol de un usuario de su empresa, **Then** el rol cambia.
2. **Given** un ADMIN, **When** elimina a un OPERADOR de su empresa, **Then** el usuario deja de existir en ella.
3. **Given** un ADMIN, **When** registra un operador desde la app, **Then** se crea con rol OPERADOR.

---

### User Story 3 — Una empresa nunca queda sin ADMIN (Priority: P2)

Como dueño, quiero que sea imposible dejar mi empresa sin administrador, para no quedar fuera de mis datos.

**Why this priority**: hoy lo evita la pantalla de la app; solo falta cubrir la API y los cambios simultáneos.

**Independent Test**: con un único ADMIN, intentar degradarlo y eliminarlo.

**Acceptance Scenarios**:

1. **Given** un único ADMIN, **When** intenta degradarse o eliminarse, **Then** recibe un error y sigue siendo ADMIN.
2. **Given** dos ADMIN, **When** uno degrada al otro, **Then** el cambio se aplica.
3. **Given** dos ADMIN, **When** cada uno degrada al otro al mismo tiempo, **Then** queda al menos uno.

---

### Edge Cases

- **ADMIN degradado con la sesión abierta:** pierde el permiso desde su siguiente operación, sin esperar a que
  vuelva a ingresar.
- **ADMIN que se degrada o se elimina habiendo otro ADMIN:** permitido, como hoy por la API.
- **Eliminar una empresa completa** (mantenimiento): sigue siendo posible; la regla del último ADMIN no lo impide.
- **Cuenta sin empresa:** no ve, modifica ni elimina usuarios. Solo puede registrar su propia empresa.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Un usuario que no es ADMIN MUST NOT modificar ningún dato de ningún usuario, incluido él mismo.
- **FR-002**: Un usuario que no es ADMIN MUST NOT eliminar a ningún usuario, incluido él mismo.
- **FR-003**: Los usuarios de la app, incluido un ADMIN, MUST NOT dar de alta usuarios directo en la base. Las altas ocurren solo por el registro de empresa y por el registro de operadores.
- **FR-004**: Un ADMIN MUST poder cambiar el rol de los usuarios de su empresa, y MUST NOT poder modificar
  ningún otro dato de ellos.
- **FR-005**: Un ADMIN MUST poder eliminar usuarios de su empresa, y MUST NOT poder modificar ni eliminar
  usuarios de otra. *(Principio III)*
- **FR-006**: Todo usuario MUST seguir viendo a los usuarios de su empresa, y solo a ellos. Una cuenta sin
  empresa no ve a ningún usuario. *(Principio III)*
- **FR-007**: El sistema MUST rechazar con error toda modificación o eliminación de un usuario que deje a una
  empresa existente sin ADMIN, también con operaciones simultáneas.
- **FR-008**: El permiso MUST evaluarse con el rol vigente al momento de cada operación.
- **FR-009**: El registro de empresa y el registro de operadores MUST seguir funcionando sin cambios en la app.

### Key Entities

- **Usuario**: persona con acceso a una empresa. Atributos relevantes: identidad de acceso, empresa, rol
  (ADMIN u OPERADOR), nombre, correo. En esta spec solo el rol es modificable, y solo por un ADMIN de la misma
  empresa.
- **Empresa**: unidad de aislamiento (principio III). Toda empresa existente tiene al menos un ADMIN.

## Success Criteria *(mandatory)*

### Measurable Outcomes

Los criterios *(auto)* se prueban contra la base y quedan como test permanente del repo.

- **SC-001** *(auto)*: OPERADOR que intenta cambiar un rol, propio o ajeno: 0 usuarios modificados.
- **SC-002** *(auto)*: OPERADOR que intenta cambiar su nombre o correo: 0 usuarios modificados.
- **SC-003** *(auto)*: OPERADOR que intenta eliminar a un ADMIN, a otro OPERADOR o a sí mismo: 0 eliminados.
- **SC-004** *(auto)*: Alta directa en su propia empresa, como OPERADOR y como ADMIN: 0 usuarios creados.
- **SC-005** *(auto)*: ADMIN que cambia un rol en su empresa: exactamente 1 usuario modificado.
- **SC-006** *(auto)*: ADMIN que intenta cambiar nombre, correo o empresa de un usuario: 0 modificados.
- **SC-007** *(auto)*: ADMIN que elimina a un OPERADOR de su empresa: exactamente 1 eliminado.
- **SC-008** *(auto)*: ADMIN de la empresa A contra usuarios de B: 0 visibles, 0 modificados, 0 eliminados.
- **SC-009** *(auto)*: OPERADOR de una empresa con N usuarios: ve exactamente N.
- **SC-010** *(auto)*: Degradar o eliminar al único ADMIN: error, y la empresa conserva 1 ADMIN.
- **SC-011** *(auto)*: 100 intentos en que dos ADMIN se degradan mutuamente a la vez: 0 empresas sin ADMIN.
- **SC-012** *(auto)*: ADMIN degradado que reutiliza la misma sesión: 0 usuarios modificados.
- **SC-013** *(auto)*: Eliminar una empresa completa: sin error y 0 usuarios restantes de ella.
- **SC-014** *(auto)*: Registrar una empresa nueva: crea 1 empresa, 1 ADMIN y 1 bodega.
- **SC-015** *(auto)*: Los 10 tests SQL existentes siguen en verde.
- **SC-016** *(manual, Sandbox)*: En la app, un ADMIN registra un operador, le cambia el rol y lo elimina, sin
  instalar una versión nueva.
- **SC-017** *(manual, Sandbox)*: Un OPERADOR que intenta restablecer la contraseña del ADMIN por la API: 403.
- **SC-018** *(auto)*: Cuenta autenticada sin empresa contra usuarios existentes: 0 visibles, 0 modificados,
  0 eliminados.
- **SC-019** *(auto)*: Con dos ADMIN en la empresa, cada uno de estos casos aplica el cambio y afecta
  exactamente a 1 usuario: un ADMIN degrada al otro, elimina al otro, se degrada a sí mismo y se elimina a sí
  mismo. La empresa conserva al menos 1 ADMIN.
- **SC-020** *(auto)*: 100 intentos en que dos ADMIN se eliminan mutuamente a la vez: 0 empresas sin ADMIN.

### Trazabilidad requisito → criterio

| Requisito | Criterios |
|---|---|
| FR-001 | SC-001, SC-002, SC-018 |
| FR-002 | SC-003, SC-018 |
| FR-003 | SC-004 |
| FR-004 | SC-005, SC-006, SC-019 |
| FR-005 | SC-007, SC-008, SC-019 |
| FR-006 | SC-008, SC-009, SC-018 |
| FR-007 | SC-010, SC-011, SC-013, SC-019, SC-020 |
| FR-008 | SC-012 |
| FR-009 | SC-014, SC-016 |

SC-015 es la red de regresión. SC-017 comprueba la consecuencia del problema original.

**Hueco declarado:** no hay un test que falle si un FR queda sin cobertura. La tabla se revisa a mano.

## Assumptions

- La app solo modifica `rol` y solo elimina usuarios; no escribe otros datos de usuarios (revisado en el código).
- El dashboard solo lee usuarios (revisado en el código).
- Producción tiene las mismas reglas que las migraciones del repo. **Por confirmar** antes de promover.
- Ninguna empresa en Producción está hoy sin ADMIN. **Por confirmar** antes de promover.
- No hay operadores que ya se hayan puesto ADMIN. **Por confirmar**: el dueño revisa la lista de ADMIN.

## Fuera de alcance

- Permisos del OPERADOR sobre productos, bodegas, lotes, proveedores, propiedades y datos de la empresa.
- Corregir que la app muestre "Rol actualizado" o "Usuario eliminado" cuando la base no aplicó el cambio. Va en
  una spec propia, porque exige publicar una versión nueva.
- Eliminar la cuenta de acceso (Auth) de un usuario eliminado de la empresa.
- Editar nombre o correo de usuarios.
- Historial de quién cambió un rol.
- Recuperación de contraseña, confirmación de correo, CAPTCHA y MFA.
- Cambios en el dashboard o en el sitio oficial.

## Clarifications

### Session 2026-12-17

- **P: ¿La base debe impedir que una empresa quede sin ADMIN?** R: Sí, en esta spec (FR-007). *(Dueño)*
- **P: ¿Qué puede modificar un ADMIN en los usuarios?** R: Solo el rol (FR-004). *(Dueño)*
- **P: ¿Se corrige aquí el aviso falso de éxito de la app?** R: No, va en una spec aparte. *(Dueño)*
- **P: Con dos ADMIN, ¿qué casos quedan como tests automáticos?** R: Los casos permitidos (degradar o
  eliminar al otro y a sí mismo) y la eliminación mutua simultánea (SC-019, SC-020). *(Dueño)*
