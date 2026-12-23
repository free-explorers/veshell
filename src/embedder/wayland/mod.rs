pub mod fractionnal_scale;
pub mod xdg;
pub mod xdg_foreign;
pub mod xwayland;

pub mod wayland {

    use std::cell::RefCell;

    use serde_json::json;
    use smithay::{
        backend::renderer::{
            gles::GlesTexture,
            utils::{
                import_surface, on_commit_buffer_handler, with_renderer_surface_state,
                CommitCounter, RendererSurfaceStateUserData,
            },
            Renderer, Texture,
        },
        input::pointer::{CursorImageStatus, CursorImageSurfaceData},
        reexports::{
            calloop::Interest,
            wayland_server::{protocol::wl_surface::WlSurface, Client, Resource},
        },
        utils::{Buffer as BufferCoords, Rectangle, Size},
        wayland::{
            compositor::{
                add_blocker, add_pre_commit_hook, get_parent, with_states,
                with_surface_tree_upward, BufferAssignment, CompositorClientState,
                CompositorHandler, CompositorState, SurfaceAttributes, TraversalAction,
            },
            dmabuf::get_dmabuf,
            fractional_scale::with_fractional_scale,
            shell::xdg::{
                self, dialog::ToplevelDialogHint, SurfaceCachedState, XdgPopupSurfaceData,
                XdgToplevelSurfaceData,
            },
        },
        xwayland::XWaylandClientData,
    };

    use crate::{
        meta_window_state::meta_window::MetaWindowPatch, state::State, Backend, ClientState,
    };

    pub struct WlSurfaceVeshellState {
        pub surface_id: u64,
        pub old_texture_size: Option<Size<i32, BufferCoords>>,
        /// The renderer commit of the last buffer handed to Flutter, the one
        /// its damage is counted from.
        pub last_buffer_commit: Option<CommitCounter>,
        /// A buffer was attached that Flutter has not been handed yet (one
        /// committed while a game draws the output).
        pub unmarked_buffer: bool,
    }

    pub fn get_surface_id(surface: &WlSurface) -> u64 {
        with_states(surface, |surface_data| {
            surface_data
                .data_map
                .get::<RefCell<WlSurfaceVeshellState>>()
                .unwrap()
                .borrow()
                .surface_id
        })
    }

    pub fn get_direct_subsurfaces(surface: &WlSurface) -> (Vec<u64>, Vec<u64>) {
        let mut subsurfaces_below = vec![];
        let mut subsurfaces_above = vec![];
        let mut above = false;

        with_surface_tree_upward(
            surface,
            (),
            |child_surface, _, ()| {
                // Only traverse the direct children of the surface
                if child_surface == surface {
                    TraversalAction::DoChildren(())
                } else {
                    TraversalAction::SkipChildren
                }
            },
            |child_surface, child_surface_data, ()| {
                if child_surface == surface {
                    above = true;
                    return;
                }

                let surface_id = child_surface_data
                    .data_map
                    .get::<RefCell<WlSurfaceVeshellState>>()
                    .unwrap()
                    .borrow()
                    .surface_id;
                if above {
                    subsurfaces_above.push(surface_id);
                } else {
                    subsurfaces_below.push(surface_id);
                }
            },
            |_, _, _| true,
        );
        (subsurfaces_below, subsurfaces_above)
    }

    impl<BackendData: Backend> CompositorHandler for State<BackendData> {
        fn compositor_state(&mut self) -> &mut CompositorState {
            &mut self.compositor_state
        }

        fn client_compositor_state<'a>(&self, client: &'a Client) -> &'a CompositorClientState {
            if let Some(state) = client.get_data::<XWaylandClientData>() {
                return &state.compositor_state;
            }
            if let Some(state) = client.get_data::<ClientState>() {
                return &state.compositor_state;
            }
            panic!("Unknown client data type")
        }

        fn new_surface(&mut self, surface: &WlSurface) {
            // Hold a commit whose dmabuf the client's GPU is still rendering
            // until that rendering finished. Composited (or scanned out)
            // early, the frame would wait on the client's fence: an uncapped
            // game always has its newest buffer in flight, so the output's
            // flip would miss its vblank. Held back, the surface keeps showing
            // its previous, finished buffer until the new one is ready.
            add_pre_commit_hook::<Self, _>(surface, |state, _display, surface| {
                // A paused game's commits apply at its limited pace.
                state.hold_limited_commit(surface);
                let dmabuf = with_states(surface, |surface_data| {
                    surface_data
                        .cached_state
                        .get::<SurfaceAttributes>()
                        .pending()
                        .buffer
                        .as_ref()
                        .and_then(|assignment| match assignment {
                            BufferAssignment::NewBuffer(buffer) => get_dmabuf(buffer).cloned().ok(),
                            _ => None,
                        })
                });
                let Some(dmabuf) = dmabuf else {
                    return;
                };
                let Some(client) = surface.client() else {
                    return;
                };
                if let Ok((blocker, source)) = dmabuf.generate_blocker(Interest::READ) {
                    let inserted = state.loop_handle.insert_source(source, move |_, _, data| {
                        let display = data.display_handle.clone();
                        data.client_compositor_state(&client)
                            .blocker_cleared(data, &display);
                        Ok(())
                    });
                    if inserted.is_ok() {
                        add_blocker(surface, blocker);
                    }
                }
            });

            let surface_id = self.get_new_surface_id();
            with_states(surface, |surface_data| {
                surface_data.data_map.insert_if_missing(|| {
                    RefCell::new(WlSurfaceVeshellState {
                        surface_id,
                        old_texture_size: None,
                        last_buffer_commit: None,
                        unmarked_buffer: false,
                    })
                })
            });
            self.surfaces.insert(surface_id, surface.clone());

            let platform_method_channel = &mut self.flutter_engine_mut().platform_method_channel;
            platform_method_channel.invoke_method(
                "new_surface",
                Some(Box::new(json!({
                    "surfaceId": surface_id,
                }))),
                None,
            );
        }

        fn new_subsurface(&mut self, surface: &WlSurface, parent: &WlSurface) {
            let surface_id = get_surface_id(surface);
            let parent_id = get_surface_id(parent);
            if let Some(meta_window) = self.get_meta_window(parent_id) {
                with_states(surface, |data| {
                    with_fractional_scale(data, |fractional| {
                        fractional.set_preferred_scale(meta_window.scale_ratio);
                    });
                });
            }

            self.subsurfaces.insert(surface_id, surface.clone());

            let platform_method_channel = &mut self.flutter_engine_mut().platform_method_channel;
            platform_method_channel.invoke_method(
                "new_subsurface",
                Some(Box::new(json!({
                    "surfaceId": surface_id,
                    "parent": parent_id,
                }))),
                None,
            );
        }

        fn commit(&mut self, surface: &WlSurface) {
            // Read before the renderer state takes it. The commit counter of
            // the renderer state cannot tell: a new buffer that declares no
            // damage leaves it as it is.
            let buffer_attached = with_states(surface, |states| {
                matches!(
                    states
                        .cached_state
                        .get::<SurfaceAttributes>()
                        .current()
                        .buffer,
                    Some(BufferAssignment::NewBuffer(_))
                )
            });
            on_commit_buffer_handler::<Self>(surface);

            let is_cursor_image = matches!(*self.cursor_image_status.lock().unwrap(),CursorImageStatus::Surface(ref cursor_surface) if cursor_surface == surface);

            if is_cursor_image {
                with_states(surface, |states| {
                    let cursor_image_attributes = states.data_map.get::<CursorImageSurfaceData>();

                    if let Some(mut cursor_image_attributes) =
                        cursor_image_attributes.map(|attrs| attrs.lock().unwrap())
                    {
                        let buffer_delta = states
                            .cached_state
                            .get::<SurfaceAttributes>()
                            .current()
                            .buffer_delta
                            .take();
                        if let Some(buffer_delta) = buffer_delta {
                            cursor_image_attributes.hotspot -= buffer_delta;
                        }
                    }
                });
            }

            let mut root_surface = surface.clone();
            while let Some(parent) = get_parent(&root_surface) {
                root_surface = parent;
            }

            // A surface whose window is actively in gaming mode is composited
            // natively: its Flutter external texture is not signalled, so a
            // game frame does not schedule a Flutter frame (no duplicate
            // rasterization, no full-output recomposite). The native render is
            // requested below instead.
            let root_surface_id = get_surface_id(&root_surface);
            let game_active = self
                .meta_window_state
                .meta_window_id_per_surface_id
                .get(&root_surface_id)
                .and_then(|id| self.meta_window_state.meta_windows.get(id))
                .is_some_and(|window| window.game_mode_activated);

            let (subsurfaces_below, subsurfaces_above) = get_direct_subsurfaces(surface);

            // Make sure Flutter knows about subsurfaces
            // because Wayland clients have the option to never commit them.
            // In Wayland, when the parent surface is committed,
            // subsurfaces are also committed recursively.
            for surface_id in subsurfaces_below.iter().chain(subsurfaces_above.iter()) {
                if let Some(surface) = self.surfaces.get(surface_id).cloned() {
                    self.commit(&surface);
                }
            }

            let surface_id = get_surface_id(surface);

            if let Some(meta_window) = self.get_meta_window(surface_id) {
                let mapped = with_renderer_surface_state(surface, |state| state.buffer().is_some())
                    .unwrap_or(false);

                // The xdg-dialog protocol can mark a toplevel as a modal
                // dialog, and toolkits present non-resizable windows by
                // constraining both axes to the same size (min == max).
                let (is_fixed_sized, is_modal) = with_states(surface, |surface_data| {
                    let Some(toplevel_data) = surface_data.data_map.get::<XdgToplevelSurfaceData>()
                    else {
                        return (false, false);
                    };
                    let dialog_hint = toplevel_data.lock().unwrap().dialog_hint;
                    let mut cached_state = surface_data.cached_state.get::<SurfaceCachedState>();
                    let cached = cached_state.current();
                    let fixed_size = cached.min_size.w > 0
                        && cached.min_size.h > 0
                        && cached.min_size == cached.max_size;
                    (fixed_size, dialog_hint == ToplevelDialogHint::Modal)
                });

                tracing::info!(
                    target: "veshell::geometry",
                    surface_id,
                    meta_window_id = %meta_window.id,
                    mapped,
                    is_fixed_sized,
                    is_modal,
                    "Updating native surface mapped state"
                );

                self.patch_meta_window(
                    MetaWindowPatch::UpdateIsFixedSized {
                        id: meta_window.id.clone(),
                        value: is_fixed_sized,
                    },
                    true,
                );

                self.patch_meta_window(
                    MetaWindowPatch::UpdateIsModal {
                        id: meta_window.id.clone(),
                        value: is_modal,
                    },
                    true,
                );

                let became_mapped = mapped && !meta_window.mapped;
                if became_mapped {
                    // The process may have re-homed into its final cgroup by
                    // the time it presents a buffer; refresh the pid table
                    // before announcing `mapped`, so matching sees it.
                    self.emit_process_info(meta_window.pid);
                }

                self.patch_meta_window(
                    MetaWindowPatch::UpdateMapped {
                        id: meta_window.id,
                        value: mapped,
                    },
                    true,
                );
            }

            with_states(surface, |surface_data| {
                self.backend_data.with_primary_renderer_mut(|renderer| {
                    if let Err(err) = import_surface(renderer, surface_data) {
                        tracing::error!("Failed to import surface: {:?}", err);
                    }
                });
                let (surface_id, old_texture_size, last_buffer_commit, unmarked_buffer) = {
                    let my_state = surface_data
                        .data_map
                        .get::<RefCell<WlSurfaceVeshellState>>()
                        .unwrap()
                        .borrow();
                    (
                        my_state.surface_id,
                        my_state.old_texture_size,
                        my_state.last_buffer_commit,
                        my_state.unmarked_buffer,
                    )
                };

                let mut binding = surface_data.cached_state.get::<SurfaceAttributes>();
                let attributes = binding.current();

                let (texture_id, size) = if let Some(data) =
                    surface_data.data_map.get::<RendererSurfaceStateUserData>()
                {
                    let mut data_ref = data.lock().unwrap();
                    let renderer_state = &mut *data_ref;
                    let texture = self
                        .backend_data
                        .with_primary_renderer_mut(|renderer| {
                            renderer_state.texture::<GlesTexture>(renderer.context_id())
                        })
                        .unwrap();

                    if let Some(texture) = texture {
                        let size = texture.size();
                        let size_changed = match old_texture_size {
                            Some(old_size) => old_size != size,
                            None => true,
                        };

                        surface_data
                            .data_map
                            .get::<RefCell<WlSurfaceVeshellState>>()
                            .unwrap()
                            .borrow_mut()
                            .old_texture_size = Some(size);

                        let texture_id = match size_changed {
                            true => None,
                            false => self
                                .texture_ids_per_surface_id
                                .get(&surface_id)
                                .and_then(|v| v.last().cloned())
                                .map(|(id, _)| id),
                        };

                        let texture_id = texture_id.unwrap_or_else(|| {
                            let texture_id = self.get_new_texture_id();
                            // Keep at most one previous texture alive for the
                            // frame in flight; release the older ones so their
                            // Flutter registrations and swapchains do not pile
                            // up when a client changes size repeatedly.
                            loop {
                                let evicted = {
                                    let texture_ids = self
                                        .texture_ids_per_surface_id
                                        .entry(surface_id)
                                        .or_default();
                                    (texture_ids.len() >= 2).then(|| texture_ids.remove(0).0)
                                };
                                match evicted {
                                    Some(evicted_id) => self.release_texture_id(evicted_id),
                                    None => break,
                                }
                            }

                            self.texture_ids_per_surface_id
                                .entry(surface_id)
                                .or_default()
                                .push((texture_id, size));
                            self.surface_id_per_texture_id
                                .insert(texture_id, surface_id);
                            if let Err(err) = self
                                .flutter_engine_mut()
                                .register_external_texture(texture_id)
                            {
                                tracing::error!(texture_id, %err, "Failed to register a texture");
                            }
                            texture_id
                        });

                        // A commit without a new buffer (a client asking for
                        // a frame callback, or changing state only) leaves the
                        // frame Flutter shows as it is: marking the texture
                        // would make the engine render a frame for nothing.
                        let new_buffer = size_changed || buffer_attached || unmarked_buffer;
                        let commit = renderer_state.current_commit();

                        if new_buffer {
                            let swapchain = self.texture_swapchains.entry(texture_id).or_default();
                            swapchain.commit(texture.clone());
                        }

                        if new_buffer && !game_active {
                            if self.surface_pacing.is_limited(surface_id) {
                                // Shown at its limited pace: the shell redraws
                                // it on the surface's next paced tick.
                                self.surface_pacing
                                    .defer_texture_mark(surface_id, texture_id);
                            } else {
                                // Only what changed since the frame Flutter has
                                // is repainted; a new texture is new as a whole.
                                let damage = renderer_state.damage_since(if size_changed {
                                    None
                                } else {
                                    last_buffer_commit
                                });
                                if let Err(err) = self
                                    .flutter_engine_mut()
                                    .mark_external_texture_frame_available_with_damage(
                                        texture_id, size, &damage,
                                    )
                                {
                                    tracing::error!(texture_id, %err, "Failed to show a frame");
                                }
                            }
                        }

                        // Only once handed to Flutter: a buffer committed
                        // while a game draws the output is marked on the next
                        // commit after it, with the damage since the last one
                        // Flutter had.
                        let mut my_state = surface_data
                            .data_map
                            .get::<RefCell<WlSurfaceVeshellState>>()
                            .unwrap()
                            .borrow_mut();
                        if new_buffer && !game_active {
                            my_state.last_buffer_commit = Some(commit);
                            my_state.unmarked_buffer = false;
                        } else if new_buffer {
                            my_state.unmarked_buffer = true;
                        }

                        (texture_id, Some(size))
                    } else {
                        (-1, None)
                    }
                } else {
                    (-1, None)
                };

                (
                    surface_id,
                    texture_id,
                    size,
                    attributes.buffer_delta,
                    attributes.buffer_scale,
                    attributes.input_region.clone(),
                )
            });

            let role = with_states(surface, |surface_data| surface_data.role);
            match role {
                Some(xdg::XDG_TOPLEVEL_ROLE) => {
                    let initial_configure_sent = with_states(surface, |surface_data| {
                        let surface_state = surface_data
                            .data_map
                            .get::<XdgToplevelSurfaceData>()
                            .unwrap()
                            .lock()
                            .unwrap();

                        surface_state.initial_configure_sent
                    });
                    if !initial_configure_sent {
                        if let Some(toplevel) = self.xdg_toplevels.get(&surface_id) {
                            toplevel.send_configure();
                        }
                    }
                }
                Some(xdg::XDG_POPUP_ROLE) => {
                    let initial_configure_sent = with_states(surface, |surface_data| {
                        let surface_state = surface_data
                            .data_map
                            .get::<XdgPopupSurfaceData>()
                            .unwrap()
                            .lock()
                            .unwrap();
                        surface_state.initial_configure_sent
                    });
                    if !initial_configure_sent {
                        if let Some(popup) = self.xdg_popups.get(&surface_id) {
                            if let Some(meta_popup) = self.get_meta_popup(surface_id) {
                                with_states(surface, |data| {
                                    with_fractional_scale(data, |fractional| {
                                        fractional.set_preferred_scale(meta_popup.scale_ratio);
                                    });
                                });
                                if let Err(err) = popup.send_configure() {
                                    tracing::warn!(?err, "Unable to configure a popup");
                                }
                            }
                        }
                    }
                }
                _ => {}
            }

            let surface_message = self.construct_surface_message(surface);

            // XWayland has no `xdg_surface.configure` equivalent for geometry:
            // the committed buffer is the authoritative size of the window
            // until the matching ConfigureNotify arrives. An X11 client can
            // commit the full-size buffer before the configure catches up, so
            // keep the shell's geometry in lockstep with the buffer instead of
            // waiting for (or synthesizing) that event.
            let committed_x11_geometry = self
                .x11_surface_per_wl_surface
                .get(surface)
                .and_then(|_| self.get_meta_window(surface_id))
                .and_then(|meta_window| {
                    let buffer_size = surface_message.buffer_size.as_ref()?;
                    let scale = meta_window.scale_ratio.max(1.0);
                    let width = (f64::from(buffer_size.0.w) / scale).round() as i32;
                    let height = (f64::from(buffer_size.0.h) / scale).round() as i32;
                    let geometry = meta_window.geometry.as_ref()?.0;
                    (width > geometry.size.w || height > geometry.size.h).then(|| {
                        (
                            meta_window.id.clone(),
                            Rectangle::from_size(Size::from((width, height))),
                        )
                    })
                });
            if let Some((id, geometry)) = committed_x11_geometry {
                self.patch_meta_window(
                    MetaWindowPatch::UpdateGeometry {
                        id,
                        value: Some(geometry.into()),
                    },
                    true,
                );
            }

            tracing::info!(
                target: "veshell::geometry",
                surface_id = surface_message.surface_id,
                role = ?surface_message.role,
                texture_id = surface_message.texture_id,
                buffer_size = ?surface_message.buffer_size,
                buffer_scale = surface_message.scale,
                buffer_delta = ?surface_message.buffer_delta,
                input_region = ?surface_message.input_region,
                subsurfaces_below = ?surface_message.subsurfaces_below,
                subsurfaces_above = ?surface_message.subsurfaces_above,
                "Sending commit_surface geometry to Flutter"
            );

            let platform_method_channel = &mut self.flutter_engine_mut().platform_method_channel;
            platform_method_channel.invoke_method(
                "commit_surface",
                Some(Box::new(json!(surface_message))),
                None,
            );

            // Fresh client damage: composite it.
            self.request_render();
        }

        fn destroyed(&mut self, _surface: &WlSurface) {
            let surface_id = with_states(_surface, |surface_data| {
                surface_data
                    .data_map
                    .get::<RefCell<WlSurfaceVeshellState>>()
                    .unwrap()
                    .borrow()
                    .surface_id
            });

            // Its text field goes with it.
            if self
                .text_fields
                .active
                .as_ref()
                .is_some_and(|field| &field.surface == _surface)
            {
                crate::text_input::field_gone(self);
            }

            // A crashed client can destroy its surface without the role's
            // teardown running (an X11 window destroyed without an unmap, for
            // example). Remove the window/popup here as a backstop, before the
            // surface bookkeeping disappears: the shell would otherwise keep a
            // tile pointing at a surface that no longer exists, and every
            // later activation/resize for it fails with `surface_doesnt_exist`.
            // Both removals are idempotent, so the ordinary role teardown that
            // already ran is unaffected.
            if let Some(meta_window_id) = self
                .meta_window_state
                .meta_window_id_per_surface_id
                .remove(&surface_id)
            {
                self.remove_meta_window(&meta_window_id);
            }
            if let Some(meta_popup_id) = self
                .meta_window_state
                .meta_popup_id_per_surface_id
                .remove(&surface_id)
            {
                self.remove_meta_popup(&meta_popup_id);
            }

            self.surfaces.remove(&surface_id);
            self.subsurfaces.remove(&surface_id);
            // Drop the surface's external textures so their Flutter
            // registrations, swapchains and bookkeeping do not outlive it.
            self.release_surface_textures(surface_id);

            let platform_method_channel = &mut self.flutter_engine_mut().platform_method_channel;
            platform_method_channel.invoke_method(
                "destroy_surface",
                Some(Box::new(json!({
                    "surfaceId": surface_id,
                }))),
                None,
            );
        }
    }
}
