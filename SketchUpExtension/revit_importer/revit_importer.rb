# Copyright (c) 2026 Arman Arisman. Licensed under the MIT License.
# See LICENSE file in the project root for full license information.

require 'sketchup.rb'
require 'json'

# Reads the JSON file produced by the Revit "Export to SketchUp" add-in and
# rebuilds the geometry inside the currently active SketchUp model:
#   - one Group per Revit element
#   - one Tag per "Category"
#   - material/color read per face
#   - "mesh" faces imported directly
#   - "cylinder" faces rebuilt as segmented quad strips with softened/smoothed
#     longitudinal edges
module RevitImporter

  COPLANAR_ANGLE_TOLERANCE_DEG = 1.0

  # Number of facets for a complete 360-degree cylindrical face.
  # Partial cylinders receive a proportional number of segments.
  CIRCLE_SEGMENTS = 24

  FULL_CIRCLE_TOLERANCE = 1e-4
  GEOMETRY_TOLERANCE = 1e-6

  # Default elements processed per UI timer tick
  BATCH_SIZE = 10

  def self.run
    prompts = ['Group elements by Level:', 'Import BIM Attributes:', 'Soften Coplanar Edges:']
    defaults = ['No', 'Yes', 'Yes']
    choices = ['Yes|No', 'Yes|No', 'Yes|No']
    input = UI.inputbox(prompts, defaults, choices, 'Revit Import Options - (c) 2026 Arman Arisman')
    return unless input

    group_by_level = (input[0] == 'Yes')
    import_bim_attrs = (input[1] == 'Yes')
    soften_edges = (input[2] == 'Yes')

    path = UI.openpanel(
      'Select the Revit export JSON file',
      '',
      'JSON files|*.json||'
    )
    return unless path

    begin
      data = JSON.parse(File.read(path))
    rescue => e
      UI.messagebox("Failed to read the JSON file:\n#{e.class}: #{e.message}\n\nCopyright (c) 2026 Arman Arisman (MIT License)")
      return
    end

    elements = data['elements'] || []
    total_elements = elements.length

    if total_elements.zero?
      UI.messagebox("The selected JSON file contains no elements.\n\nCopyright (c) 2026 Arman Arisman (MIT License)")
      return
    end

    @cancelled = false

    # Create & show progress dialog if UI::HtmlDialog is available (SketchUp 2017+)
    dialog = create_progress_dialog if defined?(UI::HtmlDialog)
    dialog&.show

    model = Sketchup.active_model
    operation_started = false

    faces_created = 0
    faces_skipped = 0
    elements_created = 0
    elements_skipped = 0
    current_index = 0

    material_cache = {}
    level_groups_map = {}

    material_for_color = lambda do |color|
      color = [200, 200, 200] unless color.is_a?(Array) && color.length >= 3

      r = [[color[0].to_i, 0].max, 255].min
      g = [[color[1].to_i, 0].max, 255].min
      b = [[color[2].to_i, 0].max, 255].min

      key = "#{r}_#{g}_#{b}"
      material_cache[key] ||= begin
        mat_name = "Revit_#{key}"
        mat = model.materials[mat_name] || model.materials.add(mat_name)
        mat.color = Sketchup::Color.new(r, g, b)
        mat
      end
    end

    begin
      model.start_operation('Import from Revit', true)
      operation_started = true
      root = model.active_entities

      batch_size = [(total_elements / 25.0).ceil, BATCH_SIZE].max

      timer_id = nil
      timer_id = UI.start_timer(0.01, true) do
        begin
          if @cancelled
            UI.stop_timer(timer_id) if timer_id
            timer_id = nil
            if operation_started
              model.abort_operation
              operation_started = false
            end
            dialog&.close
            Sketchup.status_text = 'Import from Revit cancelled.'
            UI.messagebox("Import cancelled by user.\n\nCopyright (c) 2026 Arman Arisman (MIT License)")
            next
          end

          end_index = [current_index + batch_size, total_elements].min

          (current_index...end_index).each do |element_index|
            el = elements[element_index]
            category = el['category'].to_s
            category = 'Uncategorized' if category.empty?

            layer_name = "Revit - #{category}"
            layer = model.layers[layer_name] || model.layers.add(layer_name)

            level_name = el['level'].to_s.strip
            level_name = 'Unassigned' if level_name.empty?

            if group_by_level
              level_group_name = "Level: #{level_name}"
              level_group = level_groups_map[level_name] ||= begin
                lg = root.add_group
                lg.name = level_group_name
                lg
              end
              target_entities = level_group.entities
            else
              target_entities = root
            end

            group = target_entities.add_group
            group.name = "#{category} #{el['id']}".strip
            group.layer = layer

            if import_bim_attrs
              params = el['params']
              if params.is_a?(Hash) && !params.empty?
                group.set_attribute('dynamic_attributes', '_formatversion', 1)

                params.each do |param_key, param_val|
                  next if param_key.to_s.empty?
                  str_val = param_val.to_s

                  group.set_attribute('RevitBIM', param_key.to_s, str_val)

                  safe_key = param_key.to_s.downcase.gsub(/[^a-z0-9_]/, '_')
                  group.set_attribute('dynamic_attributes', safe_key, str_val)
                  group.set_attribute('dynamic_attributes', "_#{safe_key}_label", param_key.to_s)
                  group.set_attribute('dynamic_attributes', "_#{safe_key}_access", 'NONE')
                  group.set_attribute('dynamic_attributes', "_#{safe_key}_formlabel", param_key.to_s)
                end
              end
            end

            element_faces_created = 0

            (el['faces'] || []).each_with_index do |face_data, face_index|
              unless group.valid?
                debug_error("Element #{element_index}, face #{face_index}: group became invalid")
                faces_skipped += 1
                next
              end

              begin
                entities = group.entities

                if face_data.is_a?(Hash)
                  face_type = face_data['type'] || 'mesh'
                  color = face_data['c']
                else
                  face_type = 'mesh'
                  color = nil
                end

                material = material_for_color.call(color)

                success = if face_type == 'cylinder'
                            add_cylindrical_face(entities, face_data, material)
                          else
                            verts = face_data.is_a?(Hash) ? (face_data['v'] || []) : face_data
                            add_mesh_face(entities, verts, material)
                          end

                if success
                  faces_created += 1
                  element_faces_created += 1
                else
                  faces_skipped += 1
                end
              rescue => face_error
                faces_skipped += 1
                debug_exception(face_error, "Element #{element_index}, face #{face_index}")
              end
            end

            if element_faces_created.zero?
              group.erase! if group.valid?
              elements_skipped += 1
              next
            end

            if group.valid?
              soften_coplanar_edges(group.entities) if soften_edges
              elements_created += 1
            else
              elements_skipped += 1
            end
          end

          current_index = end_index
          percent = total_elements.positive? ? ((current_index.to_f / total_elements.to_f) * 100).round : 100
          status_msg = "Imported #{current_index} of #{total_elements} elements..."

          update_progress(
            dialog,
            percent,
            status_msg,
            current_index,
            total_elements,
            elements_skipped,
            faces_created,
            faces_skipped
          )

          if current_index >= total_elements
            UI.stop_timer(timer_id) if timer_id
            timer_id = nil

            if operation_started
              model.commit_operation
              operation_started = false
            end

            close_dialog(dialog)
            Sketchup.status_text = 'Import from Revit complete.'

            UI.messagebox(
              "Import complete.\n\n" \
              "Elements created: #{elements_created}\n" \
              "Elements skipped: #{elements_skipped}\n" \
              "Faces created: #{faces_created}\n" \
              "Faces skipped: #{faces_skipped}\n" \
              "Unique materials used: #{material_cache.length}\n\n" \
              "Copyright (c) 2026 Arman Arisman (MIT License)",
              MB_MULTILINE
            )
          end
        rescue => batch_err
          UI.stop_timer(timer_id) if timer_id
          timer_id = nil
          if operation_started
            model.abort_operation
            operation_started = false
          end
          close_dialog(dialog)
          debug_exception(batch_err, 'Batch processing')
          UI.messagebox("Import failed during batch execution:\n#{batch_err.class}: #{batch_err.message}\n\nCopyright (c) 2026 Arman Arisman (MIT License)")
        end
      end
    rescue => top_err
      if operation_started
        model.abort_operation
        operation_started = false
      end
      close_dialog(dialog)

      debug_exception(top_err, 'Top-level import setup')
      UI.messagebox("Import failed to start:\n#{top_err.class}: #{top_err.message}\n\nCopyright (c) 2026 Arman Arisman (MIT License)")
    end
  end

  def self.create_progress_dialog
    dialog = UI::HtmlDialog.new({
      :dialog_title => 'Importing Revit Model',
      :preferences_key => 'RevitImporter_Progress',
      :scrollable => false,
      :resizable => false,
      :width => 380,
      :height => 255,
      :style => UI::HtmlDialog::STYLE_DIALOG
    })

    dialog.add_action_callback('cancel_import') do |_action_context|
      @cancelled = true
    end

    dialog.set_html(progress_html_content)
    dialog.center
    dialog
  end

  def self.close_dialog(dialog)
    dialog.close if dialog
  rescue => e
    debug_exception(e, 'close_dialog')
  end

  def self.update_progress(dialog, percent, status_text, current_el, total_el, el_skipped, face_created, face_skipped)
    status_bar_msg = "Importing Revit JSON: #{percent}% (#{current_el}/#{total_el})"
    Sketchup.status_text = status_bar_msg

    return unless dialog

    begin
      safe_status = escape_js(status_text)
      js = "updateProgress(#{percent}, '#{safe_status}', #{current_el}, #{total_el}, #{el_skipped}, #{face_created}, #{face_skipped});"
      dialog.execute_script(js)
    rescue => e
      debug_exception(e, 'update_progress execute_script')
    end
  end

  def self.escape_js(str)
    str.to_s.gsub('\\', '\\\\').gsub("'", "\\'").gsub("\n", ' ').gsub("\r", '')
  end

  def self.progress_html_content
    <<~HTML
      <!DOCTYPE html>
      <html>
      <head>
      <meta charset="utf-8">
      <style>
        body {
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
          background-color: #f8fafc;
          color: #0f172a;
          margin: 0;
          padding: 16px;
          user-select: none;
          box-sizing: border-box;
        }
        .title {
          font-size: 14px;
          font-weight: 600;
          margin-bottom: 12px;
          color: #0284c7;
          display: flex;
          align-items: center;
          gap: 8px;
        }
        .progress-container {
          width: 100%;
          background-color: #e2e8f0;
          border-radius: 8px;
          height: 18px;
          overflow: hidden;
          margin-bottom: 12px;
          box-shadow: inset 0 1px 2px rgba(0,0,0,0.08);
        }
        .progress-bar {
          height: 100%;
          width: 0%;
          background: linear-gradient(90deg, #0284c7, #06b6d4);
          transition: width 0.15s ease-out;
          border-radius: 8px;
        }
        .status-row {
          display: flex;
          justify-content: space-between;
          font-size: 12px;
          margin-bottom: 10px;
          color: #334155;
        }
        .percent-text {
          font-weight: 700;
          color: #0284c7;
        }
        .stats-grid {
          display: grid;
          grid-template-columns: 1fr 1fr;
          gap: 8px;
          background: #ffffff;
          padding: 10px 12px;
          border-radius: 6px;
          font-size: 12px;
          color: #64748b;
          margin-bottom: 14px;
          border: 1px solid #e2e8f0;
        }
        .stats-item span {
          color: #0f172a;
          font-weight: 600;
        }
        .btn-container {
          display: flex;
          justify-content: flex-end;
        }
        button {
          background-color: #e2e8f0;
          color: #334155;
          border: 1px solid #cbd5e1;
          padding: 6px 16px;
          border-radius: 5px;
          font-size: 12px;
          font-weight: 600;
          cursor: pointer;
          transition: all 0.2s;
        }
        button:hover {
          background-color: #ef4444;
          color: #ffffff;
          border-color: #dc2626;
        }
      </style>
      <script>
        function cancelImport() {
          var btn = document.getElementById('cancel-btn');
          if (btn) {
            btn.innerText = 'Cancelling...';
            btn.disabled = true;
          }
          if (window.sketchup && sketchup.cancel_import) {
            sketchup.cancel_import();
          }
        }
        function updateProgress(percent, statusText, elCurrent, elTotal, elSkipped, faceCreated, faceSkipped) {
          var pbar = document.getElementById('pbar');
          var ptext = document.getElementById('percent-text');
          var stext = document.getElementById('status-text');
          var ecount = document.getElementById('el-count');
          var eskipped = document.getElementById('el-skipped');
          var fcreated = document.getElementById('face-created');
          var fskipped = document.getElementById('face-skipped');

          if (pbar) pbar.style.width = percent + '%';
          if (ptext) ptext.innerText = percent + '%';
          if (stext) stext.innerText = statusText;
          if (ecount) ecount.innerText = elCurrent + ' / ' + elTotal;
          if (eskipped) eskipped.innerText = elSkipped;
          if (fcreated) fcreated.innerText = faceCreated;
          if (fskipped) fskipped.innerText = faceSkipped;
        }
      </script>
      </head>
      <body>
        <div class="title">
          <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="#38bdf8" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></svg>
          Importing Revit Model
        </div>
        <div class="progress-container">
          <div id="pbar" class="progress-bar"></div>
        </div>
        <div class="status-row">
          <span id="status-text">Preparing import...</span>
          <span id="percent-text" class="percent-text">0%</span>
        </div>
        <div class="stats-grid">
          <div class="stats-item">Elements: <span id="el-count">0 / 0</span></div>
          <div class="stats-item">Skipped Elements: <span id="el-skipped">0</span></div>
          <div class="stats-item">Faces Created: <span id="face-created">0</span></div>
          <div class="stats-item">Faces Skipped: <span id="face-skipped">0</span></div>
        </div>
        <div class="btn-container">
          <button id="cancel-btn" onclick="cancelImport()">Cancel</button>
        </div>
        <div style="font-size:10px; color:#64748b; margin-top:8px; text-align:center;">
          Copyright &copy; 2026 Arman Arisman (MIT License)
        </div>
      </body>
      </html>
    HTML
  end

  # Adds one triangulated ("mesh") face from [x,y,z] points.
  def self.add_mesh_face(entities, verts, material)
    return false unless verts.is_a?(Array) && verts.length >= 3

    pts = verts.map do |v|
      return false unless v.is_a?(Array) && v.length >= 3
      Geom::Point3d.new(v[0].to_f, v[1].to_f, v[2].to_f)
    end

    face = entities.add_face(pts)
    return false unless face && face.valid?

    face.material = material
    face.back_material = material
    true
  rescue => e
    debug_exception(e, 'add_mesh_face')
    false
  end

  # Rebuilds a cylindrical face as a strip of planar quads, then marks the
  # shared longitudinal edges soft + smooth so it renders as one curved wall.
  def self.add_cylindrical_face(entities, face_data, material)
    return false unless face_data.is_a?(Hash)

    origin_a = face_data['origin']
    axis_a = face_data['axis']
    ref_a = face_data['refDir']
    radius = face_data['radius'].to_f
    angle_span = face_data['angleSpan'].to_f
    height = face_data['height'].to_f

    return false unless vector_array?(origin_a) && vector_array?(axis_a) && vector_array?(ref_a)
    return false if radius <= GEOMETRY_TOLERANCE
    return false if height.abs <= GEOMETRY_TOLERANCE
    return false if angle_span <= GEOMETRY_TOLERANCE
    return false if angle_span > (2.0 * Math::PI + FULL_CIRCLE_TOLERANCE)

    bottom_center = Geom::Point3d.new(
      origin_a[0].to_f,
      origin_a[1].to_f,
      origin_a[2].to_f
    )

    axis_vec = Geom::Vector3d.new(
      axis_a[0].to_f,
      axis_a[1].to_f,
      axis_a[2].to_f
    )

    ref_dir = Geom::Vector3d.new(
      ref_a[0].to_f,
      ref_a[1].to_f,
      ref_a[2].to_f
    )

    return false unless axis_vec.valid? && ref_dir.valid?
    return false if axis_vec.length <= GEOMETRY_TOLERANCE
    return false if ref_dir.length <= GEOMETRY_TOLERANCE

    axis_vec.normalize!

    # Re-orthogonalize ref_dir against axis_vec (guards against FP drift).
    ref_dir = Geom::Vector3d.linear_combination(
      1.0, ref_dir,
      -ref_dir.dot(axis_vec), axis_vec
    )
    return false unless ref_dir.valid? && ref_dir.length > GEOMETRY_TOLERANCE
    ref_dir.normalize!

    full_circle = angle_span >= (2.0 * Math::PI - FULL_CIRCLE_TOLERANCE)
    effective_span = full_circle ? (2.0 * Math::PI) : angle_span

    segments = ((CIRCLE_SEGMENTS * effective_span) / (2.0 * Math::PI)).ceil
    segments = 2 if segments < 2
    segments = CIRCLE_SEGMENTS if segments > CIRCLE_SEGMENTS

    start_point = bottom_center.offset(ref_dir, radius)

    bottom_points = []
    0.upto(segments) do |i|
      if full_circle && i == segments
        # Reuse the exact same point so the seam merges reliably.
        bottom_points << bottom_points[0]
      else
        angle = effective_span * i.to_f / segments.to_f
        rotation = Geom::Transformation.rotation(bottom_center, axis_vec, angle)
        bottom_points << start_point.transform(rotation)
      end
    end

    top_points = bottom_points.map do |point|
      point.offset(axis_vec, height)
    end

    created_faces = []
    shared_edge_counts = Hash.new(0)
    shared_edges = {}

    segments.times do |i|
      pts = [
        bottom_points[i],
        bottom_points[i + 1],
        top_points[i + 1],
        top_points[i]
      ]

      face = entities.add_face(pts)
      next unless face && face.valid?

      face.material = material
      face.back_material = material
      created_faces << face

      # Edges shared by two segments are the longitudinal seams; soften those.
      face.edges.each do |edge|
        next unless edge.valid?
        id = edge.entityID
        shared_edges[id] = edge
        shared_edge_counts[id] += 1
      end
    end

    return false if created_faces.empty?

    shared_edge_counts.each do |id, count|
      next unless count >= 2
      edge = shared_edges[id]
      next unless edge && edge.valid?

      begin
        edge.soft = true
        edge.smooth = true
      rescue => e
        debug_exception(e, 'soften cylinder seam')
      end
    end

    true
  rescue => e
    debug_exception(e, 'add_cylindrical_face')
    false
  end

  # Hides triangulation diagonals only when the neighboring faces are nearly
  # coplanar. Cylinder seams are handled directly in add_cylindrical_face.
  def self.soften_coplanar_edges(entities)
    tolerance = COPLANAR_ANGLE_TOLERANCE_DEG.degrees

    entities.grep(Sketchup::Edge).each do |edge|
      next unless edge.valid?

      begin
        faces = edge.faces.select(&:valid?)
        next unless faces.length == 2

        angle = faces[0].normal.angle_between(faces[1].normal)
        next unless angle <= tolerance

        edge.soft = true
        edge.smooth = true
      rescue => e
        debug_exception(e, 'soften_coplanar_edges')
      end
    end
  rescue => e
    debug_exception(e, 'soften_coplanar_edges collection')
  end

  def self.vector_array?(value)
    value.is_a?(Array) && value.length >= 3
  end

  def self.debug_error(message)
    puts("[RevitImporter] #{message}")
  rescue
    nil
  end

  def self.debug_exception(error, context = nil)
    prefix = context ? "[RevitImporter] #{context}" : '[RevitImporter]'
    puts("#{prefix}: #{error.class}: #{error.message}")
    (error.backtrace || [])[0, 10].each { |line| puts("  #{line}") }
  rescue
    nil
  end

  def self.inspect_selected_bim_parameters
    ensure_selection_observer

    if @bim_inspector_dialog && @bim_inspector_dialog.visible?
      @bim_inspector_dialog.bring_to_front
      update_active_bim_inspector
      return
    end

    if defined?(UI::HtmlDialog)
      @bim_inspector_dialog = UI::HtmlDialog.new({
        :dialog_title => "Revit BIM Parameters Inspector",
        :preferences_key => 'RevitImporter_BIM_Inspector',
        :scrollable => true,
        :resizable => true,
        :width => 380,
        :height => 470,
        :style => UI::HtmlDialog::STYLE_DIALOG
      })

      @bim_inspector_dialog.set_on_closed do
        remove_selection_observer
      end

      @bim_inspector_dialog.set_html(bim_inspector_html_content)
      @bim_inspector_dialog.center
      @bim_inspector_dialog.show

      UI.start_timer(0.1, false) do
        update_active_bim_inspector
      end
    else
      selection = Sketchup.active_model&.selection
      if selection && !selection.empty? && selection.first.respond_to?(:attribute_dictionary)
        dict = selection.first.attribute_dictionary('RevitBIM')
        if dict && !dict.empty?
          info_lines = dict.map { |k, v| "#{k}: #{v}" }
          name_label = selection.first.name.to_s.strip
          name_label = 'Revit Element' if name_label.empty?
          UI.messagebox("Revit BIM Parameters - #{name_label}\n\n" + info_lines.join("\n") + "\n\nCopyright (c) 2026 Arman Arisman (MIT License)", MB_MULTILINE)
          return
        end
      end
      UI.messagebox("Inspect Revit BIM Parameters\n\nPlease select an imported Revit element in SketchUp first.\n\nCopyright (c) 2026 Arman Arisman (MIT License)", MB_MULTILINE)
    end
  end

  def self.ensure_selection_observer
    @selection_observer ||= BIMSelectionObserver.new
    model = Sketchup.active_model
    return unless model
    model.selection.remove_observer(@selection_observer) rescue nil
    model.selection.add_observer(@selection_observer)
  rescue => e
    debug_exception(e, 'ensure_selection_observer')
  end

  def self.remove_selection_observer
    if @selection_observer
      model = Sketchup.active_model
      model&.selection&.remove_observer(@selection_observer) rescue nil
    end
  rescue => e
    debug_exception(e, 'remove_selection_observer')
  end

  def self.update_active_bim_inspector(selection = nil)
    return unless @bim_inspector_dialog && @bim_inspector_dialog.visible?

    selection ||= Sketchup.active_model&.selection
    entity = selection&.first

    title = 'No Element Selected'
    params_hash = {}

    if entity && entity.respond_to?(:attribute_dictionary)
      dict = entity.attribute_dictionary('RevitBIM')
      if dict && !dict.empty?
        dict.each { |k, v| params_hash[k] = v }
        name_label = entity.name.to_s.strip
        title = name_label.empty? ? 'Revit Element' : name_label
      else
        name_label = entity.name.to_s.strip
        title = name_label.empty? ? 'Selected Element (No BIM Params)' : "#{name_label} (No BIM Params)"
      end
    end

    safe_title = escape_js(title)
    params_json = params_hash.to_json

    js = "updateInspectorData('#{safe_title}', #{params_json});"
    @bim_inspector_dialog.execute_script(js)
  rescue => e
    debug_exception(e, 'update_active_bim_inspector')
  end

  def self.bim_inspector_html_content
    <<~HTML
      <!DOCTYPE html>
      <html>
      <head>
      <meta charset="utf-8">
      <style>
        html, body {
          height: 100%;
          margin: 0;
          padding: 0;
          overflow: hidden;
        }
        body {
          font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
          background-color: #f8fafc;
          color: #0f172a;
          padding: 12px;
          box-sizing: border-box;
          font-size: 12px;
          user-select: text;
          display: flex;
          flex-direction: column;
        }
        .header {
          font-size: 13px;
          font-weight: 600;
          margin-bottom: 8px;
          color: #0284c7;
          white-space: nowrap;
          overflow: hidden;
          text-overflow: ellipsis;
          flex-shrink: 0;
        }
        .search-box {
          width: 100%;
          box-sizing: border-box;
          padding: 6px 10px;
          border-radius: 5px;
          border: 1px solid #cbd5e1;
          background: #ffffff;
          color: #0f172a;
          font-size: 12px;
          margin-bottom: 8px;
          outline: none;
          flex-shrink: 0;
        }
        .search-box:focus {
          border-color: #0284c7;
          box-shadow: 0 0 0 2px rgba(2, 132, 199, 0.15);
        }
        .table-container {
          flex: 1;
          min-height: 0;
          overflow-y: auto;
          border: 1px solid #e2e8f0;
          border-radius: 6px;
          background: #ffffff;
        }
        table {
          width: 100%;
          border-collapse: collapse;
        }
        th, td {
          text-align: left;
          padding: 6px 10px;
          border-bottom: 1px solid #f1f5f9;
          word-break: break-word;
        }
        th {
          background-color: #f1f5f9;
          color: #475569;
          position: sticky;
          top: 0;
          font-size: 11px;
          text-transform: uppercase;
          z-index: 1;
        }
        tr:hover {
          background-color: #f8fafc;
        }
        .param-name {
          font-weight: 600;
          color: #0284c7;
          width: 38%;
          vertical-align: top;
        }
        .param-val {
          color: #1e293b;
          vertical-align: top;
        }
        .empty-msg {
          color: #64748b;
          text-align: center;
          padding: 24px 12px;
          font-style: italic;
        }
        .disclaimer-note {
          font-size: 11px;
          color: #64748b;
          background-color: #f1f5f9;
          border: 1px solid #e2e8f0;
          border-radius: 5px;
          padding: 6px 9px;
          margin-bottom: 8px;
          line-height: 1.35;
          flex-shrink: 0;
        }
      </style>
      <script>
        function updateInspectorData(title, paramsObj) {
          var h = document.getElementById('header-title');
          if (h) h.innerText = '📋 ' + title;

          var tbody = document.getElementById('params-tbody');
          if (!tbody) return;

          tbody.innerHTML = '';
          var keys = Object.keys(paramsObj || {});

          if (keys.length === 0) {
            tbody.innerHTML = '<tr><td colspan="2" class="empty-msg">Select an imported Revit element in SketchUp to inspect its BIM parameters.</td></tr>';
            return;
          }

          keys.forEach(function(k) {
            var tr = document.createElement('tr');
            var td1 = document.createElement('td');
            td1.className = 'param-name';
            td1.innerText = k;
            var td2 = document.createElement('td');
            td2.className = 'param-val';
            td2.innerText = paramsObj[k];
            tr.appendChild(td1);
            tr.appendChild(td2);
            tbody.appendChild(tr);
          });

          filterTable();
        }

        function filterTable() {
          var q = document.getElementById('search').value.toLowerCase();
          var rows = document.querySelectorAll('tbody tr');
          rows.forEach(function(row) {
            var text = row.innerText.toLowerCase();
            row.style.display = text.indexOf(q) !== -1 ? '' : 'none';
          });
        }
      </script>
      </head>
      <body>
        <div id="header-title" class="header">📋 Revit BIM Parameters</div>
        <div class="disclaimer-note">ℹ️ <b>Static BIM Metadata:</b> Parameter values are imported from Revit and will remain static if geometry is modified in SketchUp.</div>
        <input type="text" id="search" class="search-box" placeholder="Filter parameters..." onkeyup="filterTable()">
        <div class="table-container">
          <table>
            <thead>
              <tr><th>Parameter</th><th>Value</th></tr>
            </thead>
            <tbody id="params-tbody">
              <tr><td colspan="2" class="empty-msg">Select an imported Revit element in SketchUp to inspect its BIM parameters.</td></tr>
            </tbody>
          </table>
        </div>
        <div style="font-size:10px; color:#64748b; margin-top:6px; text-align:center; flex-shrink:0;">
          Copyright &copy; 2026 Arman Arisman (MIT License)
        </div>
      </body>
      </html>
    HTML
  end

  def self.escape_html(str)
    str.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
  end

  unless file_loaded?(__FILE__)
    UI.menu('Extensions').add_item('Import from Revit (JSON)') do
      RevitImporter.run
    end

    UI.menu('Extensions').add_item('Inspect Revit BIM Parameters') do
      RevitImporter.inspect_selected_bim_parameters
    end

    UI.add_context_menu_handler do |context_menu|
      selection = Sketchup.active_model.selection
      if !selection.empty? && selection.first.respond_to?(:attribute_dictionary) && selection.first.attribute_dictionary('RevitBIM')
        context_menu.add_item('Inspect Revit BIM Parameters') do
          RevitImporter.inspect_selected_bim_parameters
        end
      end
    end

    file_loaded(__FILE__)
  end

end

# SelectionObserver to update BIM Inspector live on selection changes
class BIMSelectionObserver < Sketchup::SelectionObserver
  def onSelectionBulkChange(selection)
    RevitImporter.update_active_bim_inspector(selection)
  end

  def onSelectionCleared(selection)
    RevitImporter.update_active_bim_inspector(selection)
  end
end
