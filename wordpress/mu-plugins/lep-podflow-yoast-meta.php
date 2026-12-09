<?php
/**
 * Plugin Name: LEP Podflow Yoast meta
 * Description: Lets the podflow CLI set Yoast's SEO texts of an episode through the REST API.
 *
 * Yoast does not register its post meta for REST, and WordPress drops
 * unregistered meta from REST writes without an error. This registers the
 * keys the CLI sends (internal/targets/wordpress) for Podlove episodes,
 * writable only by users who may edit the post.
 */

add_action('init', function () {
    $keys = [
        '_yoast_wpseo_focuskw',
        '_yoast_wpseo_metadesc',
        '_yoast_wpseo_title',
        '_yoast_wpseo_opengraph-title',
        '_yoast_wpseo_opengraph-description',
    ];
    foreach ($keys as $key) {
        register_post_meta('podcast', $key, [
            'type'          => 'string',
            'single'        => true,
            'show_in_rest'  => true,
            'auth_callback' => function ($allowed, $meta_key, $post_id) {
                return current_user_can('edit_post', $post_id);
            },
        ]);
    }
});
