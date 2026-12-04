"""Keep nested provisional component IDs consistent with A2UI's final Express tree."""

import re

from a2ui.inference_formats.express.compiler import ExpressScopeSession
from a2ui.inference_formats.express.response_stream import ExpressResponseStream


class InlineScopeSession(ExpressScopeSession):
    @property
    def active_surface(self):
        if self._scope_states:
            return self._scope_states[max(self._scope_states)].surface_id
        return self.surface_id

    def _collect_ready_components(self, scope, state, ctx):
        components, pending = super()._collect_ready_components(scope, state, ctx)
        if not pending:
            # A2UI 0.12.1 retires renamed variables, but a nested Text can also
            # acquire its explicit ID after its first few letters have streamed.
            current_ids = {node["id"] for node in components}
            for old_id in state.emitted_components.keys() - current_ids:
                del state.emitted_components[old_id]
                earlier = self._earlier_scope_component(state, scope.surface_id, old_id)
                if earlier is None:
                    self.superseded_components.append((scope.surface_id, old_id))
                else:
                    components.append(earlier)
        return components, pending


class InlineExpressStream(ExpressResponseStream):
    def __init__(self, *args, stable_layout_updates=False, **kwargs):
        super().__init__(*args, **kwargs)
        self.stable_layout_updates = stable_layout_updates

    def _try_compile_and_apply_healed(self, complete_prefix, trailing_fragment):
        # The SDK previews unfinished Text literals by closing them temporarily.
        # The reserved logic node contains executable source, not a visible label.
        # Let the ordinary complete-statement path publish it once it is ready.
        if re.match(r"\s*serai_logic\s*=\s*Text\s*\(", trailing_fragment):
            return []
        if self.stable_layout_updates and self._initial_surfaces:
            # Healing an unfinished nested string also closes the surrounding
            # child list. Replacing a mounted container with this prefix hides
            # its existing tail until the actual statement arrives.
            assigned = re.match(r"\s*([^\W\d]\w*)\s*=\s*\w+\s*\(", trailing_fragment)
            if assigned and self._session.active_surface in self._initial_surfaces:
                surface = self.state.get_surface(self._session.active_surface)
                prior = surface.components_model.get(assigned[1]) if surface else None
                if prior and prior.component_tree["component"] in {
                    "Card", "Column", "Row", "List", "Frame", "Overlay", "Tabs", "Modal", "Button",
                }:
                    return []
        return super()._try_compile_and_apply_healed(complete_prefix, trailing_fragment)

    def _new_session(self):
        return InlineScopeSession(
            self._compiler, surface_id=self._parser.surface_id, version=self._parser.version
        )
